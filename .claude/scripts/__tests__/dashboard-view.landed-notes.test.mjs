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

// The card's brief row, as the engine cuts it (brief(), conveyor/pylib/snapshot/snaptail.py).
const DETAIL = ['track', 'metrics', 'earlier', 'body', 'releaseNotes', 'rounds', 'doneWhen', 'seats', 'stalls'];
const briefOf = (c) => {
  const judges = c.rounds.map((r) => r.judge).filter((j) => j?.ran), sum = (k) => judges.reduce((a, j) => a + (j[k] || 0), 0);
  const state = c.track?.steps[5].state ?? null;
  return { ...Object.fromEntries(Object.entries(c).filter(([k]) => !DETAIL.includes(k))), accepted: sum('accepted'), declined: sum('declined'),
    verdict: c.rounds.at(-1)?.verdict ?? null, pushStep: state, pushWhy: state === 'failed' ? c.track.reason : null, rev: '0' };
};
// A day of n landings, newest first; the part has the newest `whole` of them whole, as the snapshot keeps them.
function day(n, whole, over = () => ({})) {
  const data = full(), part = data.panels.landed.data, base = part.cards[0];
  const all = Array.from({ length: n }, (_, i) => ({ ...base, issue: 1000 + i, card: `c20261109T1000${i}-sample-${1000 + i}`, url: null, title: `Card ${i}`, step: 'landed',
    sha: 'abc', pushed: true, usd: 2, estimate: false, batch: null, split: null, followups: [], rollout: [], rounds: [{ round: 1, verdict: 'GO', judge: { ran: true, accepted: 1, declined: 0 } }],
    reviews: 1, fixes: 1, doneWhen: { items: 2, met: 2, failed: [] }, track: trackOf('++++++', ''), releaseNotes: { status: 'ok', built: [`Built ${i}`], decisions: [] }, ...over(i) }));
  const lands = all.filter((c) => c.split?.result !== 'split').length;
  Object.assign(part, { cards: all.slice(0, whole), brief: all.map(briefOf), count: lands, byRepo: { sample: { count: lands } } });
  return { data, all, w: () => live({ query: '?tab=overview&view=landed', open: ['landed'] }, data) };
}
const rowsOf = (w) => Array.from(shown(w, 'landed').querySelectorAll('ul.rows > li.row'));
const showAll = (w) => shown(w, 'landed').querySelector('[data-act="list-all"]');

// Bug it catches (#4830): Show all ended at the newest 20 landings while GET /history was read or failed, under a
// heading of 214.
test('Landed Today shows all 214 landings, and their count and sum agree, with the history failing', async () => {
  const d = day(214, 20), w = d.w(); // with no w.historyBody, GET history is a 404
  await settle();
  const panel = shown(w, 'landed');
  assert.equal(rowsOf(w).length, 5);
  assert.equal(showAll(w).textContent, 'Show all (214)');
  w.IntersectionObserver = class { observe() {} }; // the rows of Show all are out of view: none asks for its details
  showAll(w).click();
  assert.equal(rowsOf(w).length, 214);
  advance(w, 2000); // the figures count up
  const lines = Array.from(panel.querySelectorAll('.day-totals > p'), (p) => p.textContent);
  assert.equal(lines.length, 2);
  assert.match(lines[0], /^Today: 214 cards, \$428\.00 at list prices$/);
  assert.match(lines[1], /214 cards, \$428\.00.*214 findings accepted.*0 declined.*214 fix rounds/);
  assert.equal(w.document.querySelector('#subribbon [data-sub="landed"] .sub-count').textContent, '214');
  // An engine with no brief list: the panel never says that its 20 are the day.
  const old = clone(d.data);
  delete old.panels.landed.data.brief;
  snap(w, old);
  assert.equal(rowsOf(w).length, 20);
  assert.match(panel.querySelector('.day-totals').textContent, /Showing 20 of 214 cards/);
});

// Bug it catches (#4830): a row past the newest 20 stayed without its notes, each row asked for its own, or a failed
// read took the row away or could not be tried again.
test('Landed Today reads the details of the rows in view in one request, and a failed one shows Retry', async () => {
  const { data, all, w: open } = day(40, 1), w = open();
  const asked = (url) => new URLSearchParams(url.slice(url.indexOf('?'))).get('cards').split(',');
  const ids = (from, to) => all.slice(from, to).map((c) => c.card);
  assert.match(rowsOf(w)[0].textContent, /Built 0/);
  assert.match(rowsOf(w)[1].querySelector('.row-meta + .landed-unread').textContent, /^Loading details…$/);
  // The Inspector of such a row must not say that the card has no steps or reviews.
  rowsOf(w)[1].querySelector('[data-act="inspect"]').click();
  const body = w.document.querySelector('#card-inspect .insp-body');
  assert.equal(body.textContent, 'Loading details…');
  await settle(); await settle();
  assert.deepEqual(w.landedAsks.map(asked), [ids(1, 5)]);
  assert.equal(body.textContent, 'Could not load the details.');
  assert.equal(rowsOf(w).length, 5);
  const failed = rowsOf(w)[1];
  assert.match(failed.querySelector('.landed-unread').textContent, /^Could not load the details\. Retry$/);
  w.landedReply = { ok: true, status: 200, json: () => Promise.resolve({ cards: all }) };
  const build = failed.querySelector('.landed-build-details');
  build.firstChild.click();
  failed.querySelector('[data-act="landed-retry"]').click();
  await settle(); await settle();
  assert.deepEqual(w.landedAsks.slice(1).map(asked), [ids(1, 5)], 'one Retry reads all the failed rows in one request');
  assert.equal(rowsOf(w)[1], failed);
  assert.match(failed.querySelector('.landed-built').textContent, /Built 1/);
  assert.ok(build.isConnected && build.open && build.querySelector('.reviews > li'));
  assert.equal(w.document.activeElement, build.firstChild);
  assert.ok(body.querySelector('details.track-detail'), 'the open Inspector gets the steps');
  // Only the rows in view ask, 20 at most in one request.
  let seen;
  w.IntersectionObserver = class { constructor(fn) { seen = fn; } observe() {} };
  showAll(w).click();
  await settle();
  assert.equal(w.landedAsks.length, 2);
  seen(rowsOf(w).slice(5, 30).map((target) => ({ target, isIntersecting: true })));
  for (let i = 0; i < 4; i += 1) await settle();
  assert.deepEqual(w.landedAsks.slice(2).map(asked), [ids(5, 25), ids(25, 30)]);
  // A card whose brief row did not change is not read again; one whose row changed is, and keeps what it shows until then.
  const next = clone(data);
  next.panels.landed.data.brief[2].rev = '1';
  snap(w, next);
  assert.match(rowsOf(w)[2].textContent, /Built 2/);
  await settle(); await settle();
  assert.deepEqual(w.landedAsks.slice(4).map(asked), [ids(2, 3)]);
});

// Bug it catches (#4830): a batch, a split umbrella, a card already fixed, one already on main, one whose issue stayed
// open or one with no issue looked different when its row came from the brief list.
test('Landed Today draws each kind of card from its brief row as from the whole card', async () => {
  const pair = [0, 1].map((i) => `c20261109T1000${i}-sample-${1000 + i}`);
  const kinds = [{ batch: pair }, { batch: pair, pushed: false }, { step: 'closed', split: { result: 'split', filed: [3] }, sliced: true },
    { step: 'closed', pushed: null }, { sha: '', pushed: null }, { issue: 0, body: 'Find **cards**', track: { ...trackOf('+++++!', ''), reason: 'GitHub did not close the issue: no answer' } },
    { pushed: false, followups: [9], track: trackOf('+++++>', ''), rounds: [{ round: 1, verdict: 'NO-GO', judge: { ran: true, accepted: 1, declined: 2 } }] }];
  const drawn = async (whole) => {
    const { all, w: open } = day(kinds.length, whole, (i) => kinds[i]), w = open();
    await settle(); // the first draw's request failed: nothing answers it yet
    w.landedReply = { ok: true, status: 200, json: () => Promise.resolve({ cards: all }) };
    shown(w, 'landed').querySelector('[data-act="landed-retry"]')?.click();
    showAll(w)?.click();
    await settle(); await settle(); await settle();
    return [shown(w, 'landed').querySelector('.panel-body').innerHTML.replace(/ enter"/g, '"'), (w.landedAsks || []).length];
  };
  const [[whole, none], [brief, some]] = [await drawn(kinds.length), await drawn(1)];
  assert.equal(none, 0);
  assert.ok(some > 0);
  for (const said of ['One landing of 2 cards', 'Split, not built', 'Already fixed', 'Already on main', 'Issue still open', 'In this push', '1 became a follow-up', 'Card text']) {
    assert.ok(whole.includes(said), said);
  }
  assert.deepEqual(brief.split(/(?=<)/), whole.split(/(?=<)/));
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

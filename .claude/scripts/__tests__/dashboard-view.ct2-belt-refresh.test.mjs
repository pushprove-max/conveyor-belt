// SPDX-License-Identifier: Apache-2.0
// What a refresh of the belt keeps and draws again on the page: the Card Inspector's review blocks (parts/belt-inspect.js
// drawReviews) and Belt 3D's open details (panels/belt3d.js details). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cases, deliver, next, full, iso, settle, expand, P, T0, frames } from './dashboard-view.helpers.mjs';
import { v2, live, two, shown, inspectSteps, key, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: the review block was keyed on the whole review, and the snapshot turns a NO-GO review's fixed from
// false to true once its fix starts (track.jq reviews), so the open Inspector put a new block in its place: the block
// flashed and a control in it lost the keyboard. No part of the block draws fixed.
test('Card Inspector: a review keeps its block when its fix starts', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  c.reviews[0].fixed = false;
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  const was = $(w, '#card-inspect .insp-body > section.insp-review');
  assert.ok(was, 'the Reviews tab draws the NO-GO review');
  const d2 = full();
  d2.panels.belt.data.cards[0].reviews[0].fixed = true;
  next(w, d2);
  assert.equal($(w, '#card-inspect .insp-body > section.insp-review'), was, 'the review block is the same node after its fix started');
});

// Bug it catches: a new review of the card changed its count of reviews, so the open review fold read its findings
// again and drew them anew: the Reviewed lines fold the reader had open came back closed.
test('Card Inspector: an open Reviewed lines stays open when a new review of the card finishes', async () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  const finding = { text: '[P2] src/a.sh:2 The comment says adds two. Proof: the line prints the sum.' };
  w.reviewsReply = { ok: true, status: 200, json: () => Promise.resolve({ reviews: [{ round: c.reviews[0].round, time: '2026-11-09T01:15:00Z', findings: [finding] }] }) };
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  $(w, '#card-inspect section.insp-review details.review-fold').open = true;
  await settle(); await settle();
  const lines = () => $(w, '#card-inspect details.review-fold details.finding-lines');
  assert.ok(lines(), 'the finding shows its Reviewed lines');
  lines().open = true;
  await settle();
  const d2 = full(), c2 = d2.panels.belt.data.cards[0];
  c2.reviews.push({ ...c2.reviews[0], round: c2.reviews[0].round + 1, verdict: 'GO' });
  next(w, d2);
  await settle(); await settle(); await settle();
  assert.equal(w.reviewsAsks.length, 2, 'the new count reads the findings again');
  assert.ok(lines() && lines().open, 'the Reviewed lines the reader opened came back closed');
});

// Bug it catches: each Stages column kept its own list, so a card that moved from Build to Review was a new node and
// the Inspect button the Inspector was opened from left the page: Escape had no control to give the focus back to.
test('Stages: Escape gives the focus back to Inspect after the card moved to another column', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), step = (s) => { const d = full(); Object.assign(d.panels.belt.data.cards[0], { step: s, track: null }); return d; };
  const d = step('build'), c = d.panels.belt.data.cards[0];
  deliver(w, d);
  shown(w, 'belt').querySelector('[data-belt-view="stages"]').click();
  const go = shown(w, 'belt').querySelector(`.stage-col[data-stage="Build"] .pcard[data-key="${c.repo}:${c.card}"] .pcard-go`);
  assert.ok(go, 'the card is in Build');
  go.click();
  assert.equal($(w, '#card-inspect').hidden, false, 'Inspect opens the Card Inspector');
  next(w, step('review'));
  assert.ok(shown(w, 'belt').querySelector(`.stage-col[data-stage="Review"] .pcard[data-key="${c.repo}:${c.card}"]`), 'the card moved to Review');
  key(w, 'Escape');
  assert.equal(w.document.activeElement, go, 'the focus is not on the Inspect button the Inspector was opened from');
  assert.ok(go.isConnected, 'the Inspect button left the page');
});

// Belt 3D with its floor stubbed: no WebGL in jsdom, so the scene is a stub that hands the page its pick().
const SCENE = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.DASH_BELT3D_SCENE = { createScene(o) { window.b3pick = o.pick; return { frame() { return true; }, resize() {} }; } };`;

// Bug it catches: the open details' signature left out the state of each card the open card waits on, so when only
// #20 changed (picked: from Queued onto the belt) the details of #24, which waits on it, kept the Queued chip.
test('Belt 3D: open details show the new state of the card it waits on', async () => {
  const w = v2({ tab: 'belt3d', extra: SCENE }), d = full();
  expand(w, 'belt3d');
  deliver(w, d);
  await settle();  // the scene's module promise (load()) hands the page its pick()
  w.b3pick('sample#24');
  const chip = () => $(w, '.b3-detail .b3-dep .chip, .b3-detail .b3-dep [class*="chip"]');
  assert.equal(chip().textContent.trim(), 'Queued', 'before: #20 is queued');
  const d2 = full(), b = d2.panels.belt3d.data;
  b.queue.next.shift();
  b.belt.push({ repo: 'sample', card: 'c8-20', issue: 20, title: 'Next up', url: `${P}/20`, step: 'build', stepAt: iso(T0 - 60000), landed: false, waitsOn: null, usd: null, turns: null, reviews: [] });
  next(w, d2);
  assert.notEqual(chip().textContent.trim(), 'Queued', 'after #20 was picked, the details of #24 still say Queued');
  assert.match(chip().textContent, /Build/, 'the chip says the step #20 is in now');
});

// Bug it catches (#3550 E4 & E2): a scoped Board SSE event dropped widgetshop board data while Card Inspector was open
// on a widgetshop card (showing "Reading the Board data of widgetshop…"); once closed, later widgetshop updates must
// not keep fetching GET /part?tab=overview.
test('Card Inspector keeps other project seats visible across scoped Board updates and stops fetching once closed', async () => {
  const mkSnap = (rev, wRev) => {
    const d = two();
    d.panels.belt.data.cards[0].repo = 'widgetshop';
    d.panels.board.data = { ...d.panels.board.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {} };
    d.panels.rules.data = { ...d.panels.rules.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {} };
    delete d.panels.declined.data.heals;
    d.panels.declined.data.healsSummary = { active: 0, byRepo: {} };
    return {
      ...d,
      revsRun: 'run-a',
      revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), board: rev },
      partRevs: { board: { sample: 1, widgetshop: wRev }, rules: { sample: 1, widgetshop: 1 }, declined: { heals: 1 } },
    };
  };
  const first = mkSnap(1, 1);
  const card = first.panels.belt.data.cards[0];
  const widgetBoard = (model) => {
    const b = { ...two().panels.board.data, repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {} };
    b.building = [{ repo: 'widgetshop', card: card.card, issue: card.issue, step: 'build', seats: { run: { builder: { model, effort: 'high', by: 'judge' } } } }];
    return b;
  };
  let curBoard = widgetBoard('gpt-v1');
  let releaseRefresh = null;
  let ovCalls = 0;
  const w = live({ query: '?tab=overview&view=active&repo=sample' }, first);
  w.partBody = (url) => (url === 'part?repo=widgetshop&tab=overview'
    ? { panels: { board: { error: null, data: curBoard }, rules: { error: null, data: { ...two().panels.rules.data, repo: 'widgetshop', others: {} } } } }
    : null);
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=widgetshop&tab=overview') {
      ovCalls += 1;
      if (ovCalls === 2) return new Promise((r) => { releaseRefresh = () => r(baseFetch(url, opt)); });
    }
    return baseFetch(url, opt);
  };
  frames(w);

  // Open Card Inspector on the widgetshop card and switch to Seats & Actions.
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  await settle(); await settle();
  frames(w);
  assert.ok($(w, '#card-inspect .board-seats'), 'Card Inspector loaded widgetshop seats');
  assert.equal($(w, '#card-inspect .board-reading'), null, 'no reading placeholder after load');

  // Scoped Board event bumps widgetshop partRev: Inspector keeps seats visible during background refresh.
  w.partAsks = [];
  curBoard = widgetBoard('gpt-v2');
  const s2 = mkSnap(2, 2);
  w.sources[0].emit('panel', { id: 'board', rev: 2, partRevs: { sample: 1, widgetshop: 2 }, part: s2.panels.board, updatedAt: s2.updatedAt });
  await settle();
  frames(w);
  assert.equal($(w, '#card-inspect .board-reading'), null, 'Card Inspector does not revert to "Reading the Board data"');
  assert.ok($(w, '#card-inspect .board-seats'), 'Card Inspector keeps widgetshop seats visible while refreshing');
  assert.ok(releaseRefresh, 'background GET /part?repo=widgetshop&tab=overview started');
  releaseRefresh();
  await settle(); await settle();
  frames(w);
  assert.ok($(w, '#card-inspect .board-seats').textContent.includes('gpt-v2'), 'Card Inspector updates seats in place');

  // Close Card Inspector: a later widgetshop Board bump sends zero background tab=overview fetch.
  key(w, 'Escape');
  w.partAsks = [];
  const s3 = mkSnap(3, 3);
  w.sources[0].emit('panel', { id: 'board', rev: 3, partRevs: { sample: 1, widgetshop: 3 }, part: s3.panels.board, updatedAt: s3.updatedAt });
  await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=overview')), [], 'closed Inspector sends zero background overview fetch');
});

// Bug it catches (h8a0e1f818b76, hf8aea850d074): a new dollar total changed the 'cost' key of pieces() (panels/belt.js),
// so pieces() replaced the whole .live-cost span, including the unchanged token tile.
test('On the belt: a cost refresh updates dollars in place and keeps .live-cost and its token tile', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  Object.assign(c, { reading: true, usd: 1.25, tokens: { claude: 1000, codex: 500 } });
  deliver(w, d);
  const row = shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`);
  const cost = row.querySelector('.live-cost'), num = cost.querySelector('.num'), tile = cost.lastChild;
  assert.ok(cost && num && tile, 'the belt row draws .live-cost with its dollar figure and token tile');
  assert.equal(num.textContent, '$1.25');
  const d2 = full();
  Object.assign(d2.panels.belt.data.cards[0], { reading: true, usd: 2.5, tokens: { claude: 1000, codex: 500 } });
  next(w, d2);
  assert.equal(row.querySelector('.live-cost'), cost, '.live-cost was replaced on a cost refresh');
  assert.equal(cost.querySelector('.num'), num, 'the dollar figure node was replaced');
  assert.equal(cost.lastChild, tile, 'the unchanged token tile was replaced');
  w.Date.now = () => T0 + 1000;
  w.frames.splice(0).forEach((fn) => fn());
  assert.equal(num.textContent, '$2.50', 'the dollar figure updated in place');
});

// Bug it catches (h8a0e1f818b76, hf8aea850d074): moving from Test to Land in the open Card Inspector called
// panel.replaceChildren() on Steps & Timeline, rebuilding details.track-detail and its timeline container.
test('Card Inspector: moving from Test to Land keeps the open timeline container and retimes the new step', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] });
  const snap = (records, since) => {
    const d = full(), c = d.panels.belt.data.cards[0];
    c.track = { ...c.track, at: records[records.length - 1].name, since, records };
    return d;
  };
  const d1 = snap([
    { name: 'building', state: 'done', sec: 120, at: iso(T0 - 240000) },
    { name: 'tests', state: 'now', sec: null, at: null },
  ], iso(T0 - 60000));
  const card = d1.panels.belt.data.cards[0].card;
  deliver(w, d1);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${card}"]`));
  const track6 = $(w, '#card-inspect .insp-body > ol.track6');
  const det = $(w, '#card-inspect .insp-body > details.track-detail');
  const ol = det.querySelector(':scope > ol.timeline'), first = ol.children[0];
  assert.ok(track6 && det && ol && first, 'Steps & Timeline drew its track and timeline');
  const d2 = snap([
    { name: 'building', state: 'done', sec: 120, at: iso(T0 - 240000) },
    { name: 'tests', state: 'done', sec: 60, at: iso(T0 - 30000) },
    { name: 'landing', state: 'now', sec: null, at: null },
  ], iso(T0 - 30000));
  next(w, d2);
  assert.equal($(w, '#card-inspect .insp-body > ol.track6'), track6, 'track6 was replaced');
  assert.equal($(w, '#card-inspect .insp-body > details.track-detail'), det, 'details.track-detail was replaced');
  assert.equal(det.querySelector(':scope > ol.timeline'), ol, 'ol.timeline was replaced');
  assert.equal(ol.children[0], first, 'existing Build step row was replaced');
  assert.equal(ol.children.length, 3, 'Land step was added');
  assert.equal(typeof det.retime, 'function', 'kept timeline has retime for the running Land step');
  const landDur = ol.children[2].querySelector(':scope > .tl-dur');
  const before = landDur.textContent;
  w.Date.now = () => T0 + 90000;
  det.retime();
  assert.notEqual(landDur.textContent, before, 'retime updates the live Land step duration on the kept timeline');
});

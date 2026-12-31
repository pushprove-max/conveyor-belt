// SPDX-License-Identifier: Apache-2.0
// The Board updates a panel in place at each refresh (#1935, part 1 of #1930): the shared setters (setText and setAttr
// in parts/app-parts.js, toggle in parts/app-text.js) write only a value that differs, and a panel on the list below keeps each row node it
// already has, shows the new text in it, adds and takes out only the rows that came or left, and calls no
// replaceChildren on its body or on a kept row. Bug it catches: each 15 s refresh rebuilt a panel's rows, so the page
// jumped, flashed and lost open folds while the owner read it. Later parts of #1930 add their panels to PANELS.
// Shared setup: dashboard-view.helpers.mjs; the page is index.html, as v2() of dashboard-view.ct2-helpers.mjs builds it.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { v2, coreOf, telemetryPage, shown } from './dashboard-view.ct2-helpers.mjs';
import { panel, expand, deliver, next, full, clone, seen, tick, frames, settle, P, VIEW, cases, factText } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const RENAMED = ' (renamed)';

// Bug it catches: a setter that writes the same value again is a change to the page (a mutation) at every refresh:
// a selection in the text is lost and a screen reader reads it again. Each must write only when the value differs.
test('setText, setAttr and toggle change a node only when the value differs', () => {
  // The setters as app.js hands them to its parts: app.toggleClass is the panels' ctx.toggle.
  const w = v2(), { setText, setAttr, toggleClass } = coreOf(w), d = w.document;
  const node = d.createElement('span');
  node.className = 'row';
  d.body.append(node);
  const seen = new w.MutationObserver(() => {});
  seen.observe(node, { attributes: true, childList: true, characterData: true, subtree: true });
  const writes = () => seen.takeRecords().length;
  // [what is done, the call, the writes it makes, what the node is after it]
  const steps = [
    ['setText new', () => setText(node, 'Build'), 1, () => node.textContent === 'Build'],
    ['setText same', () => setText(node, 'Build'), 0, () => node.textContent === 'Build'],
    ['setText a number as its text', () => setText(node, 3), 1, () => node.textContent === '3'],
    ['setText the same number', () => setText(node, 3), 0, () => node.textContent === '3'],
    ['setText null empties it', () => setText(node, null), 1, () => node.textContent === ''],
    ['setText empty on empty', () => setText(node, ''), 0, () => node.textContent === ''],
    ['setAttr new', () => setAttr(node, 'data-issue', 12), 1, () => node.getAttribute('data-issue') === '12'],
    ['setAttr same', () => setAttr(node, 'data-issue', '12'), 0, () => node.getAttribute('data-issue') === '12'],
    ['setAttr other value', () => setAttr(node, 'data-issue', 13), 1, () => node.getAttribute('data-issue') === '13'],
    ['setAttr null takes it off', () => setAttr(node, 'data-issue', null), 1, () => !node.hasAttribute('data-issue')],
    ['setAttr undefined when off', () => setAttr(node, 'data-issue', undefined), 0, () => !node.hasAttribute('data-issue')],
    ['toggle on', () => toggleClass(node, 'bad', true), 1, () => node.className === 'row bad'],
    ['toggle on again', () => toggleClass(node, 'bad', true), 0, () => node.className === 'row bad'],
    ['toggle off', () => toggleClass(node, 'bad', false), 1, () => node.className === 'row'],
    ['toggle off again', () => toggleClass(node, 'bad', 0), 0, () => node.className === 'row'],
  ];
  for (const [what, call, n, after] of steps) {
    call();
    assert.equal(writes(), n, `${what}: ${n} write(s) to the node (${node.outerHTML})`);
    assert.ok(after(), `${what}: the node is ${node.outerHTML}`);
  }
});

// The panels of #1940 are drawn in place by ctx.patch (patch in parts/app-parts.js). Bugs it
// catches: a kept button showed the words of the draw it was made in (Run One after a refresh to Two); a button drawn
// the same was put in anew at each refresh (the Board's speed); a figure that counts to its new value counted on a
// copy off the page, so the page kept its old value; a refresh while the owner typed took the field and its text
// away, or armed Delete lost its arming; the button the owner was on was put in anew and the focus fell off it.
test('patch keeps a row, its parts and a button drawn the same, puts in a changed control and a counting figure anew, and keeps the field in use and an armed button', () => {
  const w = v2(), { patch } = coreOf(w), d = w.document, box = d.createElement('ul');
  d.body.append(box);
  const el = (tag, cls, text) => { const n = d.createElement(tag); n.className = cls; n.textContent = text; return n; };
  const draw = (title, counts) => {
    const li = el('li', 'row', ''), num = el('span', 'num', '3');
    li.dataset.key = 'card:1';
    num.tweening = counts;
    li.append(el('span', 'title', title), el('button', 'btn', 'Go'), el('button', 'btn btn-run', `Run ${title}`), el('input', 'field', ''), el('button', 'btn btn-quiet', 'Delete'), num);
    return [li];
  };
  patch(box, draw('One', false));
  const row = box.firstElementChild, [title, go, run, field, del, num] = row.children;
  field.focus(); field.value = 'typed'; field.dispatchEvent(new w.Event('input', { bubbles: true })); del.dataset.armed = '';
  patch(box, draw('Two', true));
  const now = Array.from(row.children);
  assert.equal(box.firstElementChild, row, 'the row is the node it was');
  assert.ok(now[0] === title && title.textContent === 'Two', `the title is the node it was, with its new text: ${row.outerHTML}`);
  assert.equal(now[1], go, 'a button drawn the same stays the node it is');
  assert.ok(now[2] !== run && now[2].textContent === 'Run Two', `a button drawn otherwise comes anew: ${now[2].outerHTML}`);
  assert.ok(now[3] === field && field.value === 'typed' && d.activeElement === field, 'the field in use stays, with its text and the focus');
  assert.equal(now[4], del, 'a button its first click armed stays: its second click acts');
  assert.notEqual(now[5], num, 'a figure that counts to its new value is put in: it counts on its own node');
  now[2].focus();
  patch(box, draw('Three', false));
  assert.ok(row.children[2] !== now[2] && d.activeElement === row.children[2], 'the changed button the owner was on comes anew with the focus');
});

// A panel on the guard's list: its tab and boot options, its rows (key -> row node) and each row's title node in the
// body, and how its part changes. rename: the same rows, each title with RENAMED after it. churn: one row leaves
// (gone: the keys of its rows) and one comes (came); churned: a kept row's part and the new text the churn gives it.
const SCENE = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.DASH_BELT3D_SCENE = { createScene() { return { frame() { return true; }, resize() {} }; } };`;
const byKey = (nodes, keyOf) => new Map(Array.from(nodes, (n) => [keyOf(n), n]));
const newCard = (c, card, issue) => Object.assign(clone(c), { card, issue, title: `New card ${issue}`, url: `${P}/${issue}` });
// The Rules tab's presets and model prices: a saved preset, and the built-in prices with two models that also ran
// (one priced, one with no price).
const PRESET = (id, what) => ({ id, name: `Preset ${id}`, from: null, version: 1, what, builtin: false, set: { cap: 1 } });
// A Self-heals entry of project sample, its finding at a file and line, not seen again.
const HEAL = (id, area, what) => ({ repo: 'sample', repoUrl: 'https://github.com/example/sample', id, card: `c3-${id}`, issue: 63, url: `${P}/63`, from: 'review',
  seen: null, sightings: null, time: '2026-11-01T10:00:00Z', area, effect: 'self-heals', why: 'the next turn picks it up', finding: `[P2] src/${id}.js:4 ${what}` });
const selfhealsData = (d) => {
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
    entries: [HEAL('h1', 'area:board', 'a row waits'), HEAL('h2', 'area:board', 'a label lags'), HEAL('h3', 'area:engine/merge', 'a retry runs')],
    docs: { areas: [], entries: [HEAL('d1', 'area:docs', 'the page omits it'), HEAL('d2', 'area:docs', 'the guide lags')] } }];
};
const price = (model, input, output) => ({ model, input, output, cacheRead: input / 10, cacheWrite: input * 1.25 });
const PRICES = {
  builtIn: [price('claude-opus-5-5', 4, 20), price('claude-sonnet-5-5', 2, 10), price('gpt-6.1-sol', 2, 10), price('gpt-6-astra', 10, 50)],
  overrides: {}, names: { 'claude-opus-5-5': 'Opus 5.5', 'claude-sonnet-5-5': 'Sonnet 5.5', 'gpt-6.1-sol': 'GPT-6.1 Sol', 'gpt-6-astra': 'GPT-6 Astra' },
  seen: [{ model: 'claude-sonnet-4.6', sessions: 3, routes: [], as: null }, { model: 'claude-sonnet-5-5', sessions: 2, routes: [], as: null }],
};
const PANELS = [
  { id: 'belt', opts: {},
    rows: (body) => byKey(body.querySelectorAll('ul.belt > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .title'),
    // A card moves on to its next review, the review before it done: its issue link (which may hold the focus) and its
    // earlier review's line stay the nodes they were (bug: a new step drew the head again, a new review all the lines).
    rename: (d) => d.panels.belt.data.cards.forEach((c) => {
      c.title += RENAMED;
      if (c.card !== 'c3-63') return;
      c.review = 3; c.track.label = 'review 3 of 3';
      c.reviews.push({ round: 2, verdict: 'NO-GO', counts: c.reviews[0].counts, sec: 120, fixed: true });
    }),
    parts: (row) => [row.querySelector(':scope > .row-main .issue'), row.querySelector(':scope > .reviews > li')].filter(Boolean),
    churn: (d) => { const cs = d.panels.belt.data.cards; cs.push(newCard(cs[1], 'c8-80', 80)); cs.shift(); },
    gone: ['sample:c3-63'], came: ['widgetshop:c8-80'] },
  { id: 'needs', opts: {},
    // The cards that wait (one first read from its records) or are blocked (one with the Foreman's note), an issue that
    // waits for the yes before its build, and an entry of a kind with no row of its own.
    base: (d) => {
      const n = d.panels.needs.data;
      n.kinds = [...n.kinds, { kind: 'newKind', from: ['needsYou', 'newKind'], title: 'A new kind' }];
      n.entries = { newKind: [{ repo: 'sample', issue: 40, title: 'A new kind of wait', reason: 'it waits on the owner', since: n.cards.waiting[0].since, url: `${P}/40` }] };
      n.cards.waiting[0].fromRecords = true;
      n.cards.blocked[0].foreman = { note: 'looking at the logs', ask: false, since: n.cards.blocked[0].since };
      n.cards.before = [{ repo: 'sample', issue: 14, title: 'Green Pay', section: 'Staff see a green button.', since: n.cards.waiting[0].since, url: `${P}/14` }];
    },
    rows: (body) => byKey(body.querySelectorAll(['waiting', 'blocked', 'foremanHas', 'before', 'newKind'].map((g) => `[data-group="${g}"] li[data-key]`).join(', ')), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .title'),
    // Bugs it catches: a new Foreman note, or the whole card read after its records, drew the row anew; and a row kept
    // showed its old section, note or reason, as each was drawn only when the row was made.
    rename: (d) => {
      const n = d.panels.needs.data;
      [...n.cards.waiting, ...n.cards.blocked, ...n.cards.before, ...n.entries.newKind].forEach((x) => { x.title += RENAMED; });
      n.entries.newKind[0].reason = 'it still waits on the owner';
      delete n.cards.waiting[0].fromRecords;
      n.cards.waiting[0].sentence = 'Staff see a new blue button.';
      n.cards.blocked[0].foreman.note = 'fix card filed';
      n.cards.before[0].section = 'Staff see a blue button.';
    },
    renamed: (body) => [
      [body.querySelector('[data-group="newKind"] li > .reason'), 'it still waits on the owner'],
      [body.querySelector('[data-group="waiting"] li > .reason'), 'What customers or staff will see: Staff see a new blue button.'],
      [body.querySelector('[data-group="foremanHas"] li > .foreman-note'), /^Foreman: fix card filed · /],
      [body.querySelector('[data-group="before"] li'), /Staff see a blue button\./],
    ],
    parts: (row) => [row.querySelector(':scope > .row-main > .issue'), row.querySelector(':scope > .yes input')].filter(Boolean),
    churn: (d) => { const c = d.panels.needs.data.cards; c.waiting.push(newCard(c.waiting[0], 'c9-90', 90)); c.blocked = []; },
    gone: ['blocked:c2-13'], came: ['waiting:c9-90'] },
  // Its rows are the list of all cards (li, keyed by card) and each lane's labels on the floor (by issue).
  { id: 'belt3d', opts: { tab: 'belt3d', extra: SCENE },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.b3-list > li'), (n) => n.dataset.key), ...byKey(body.querySelectorAll('.b3-nm'), (n) => `lane:${n.dataset.issue}`)]),
    title: (row) => (row.matches('.b3-nm') ? row.lastChild : row.querySelector('.b3-row-title')),
    rename: (d) => {
      const b = d.panels.belt3d.data;
      [...b.belt, ...b.needs, ...b.landed, ...Object.values(b.queue).flat()].forEach((c) => { c.title += RENAMED; });
    },
    churn: (d) => { const b = d.panels.belt3d.data.belt; b.push(newCard(b[1], 'c8-80', 80)); b.shift(); },
    gone: ['lane:63', 'card:sample:c3-63'], came: ['lane:80', 'card:widgetshop:c8-80'] },
  // #1936, the Board page's three panels (panels/board.js, its rows put in place by parts/board-rows.js).
  // Pause and stop: its rows are the parts of the loop's state and of the weekly limit, and the bar's buttons. Only the
  // reason has text of its own to rename: the others are labels, a figure or a button, checked as the nodes they were.
  { id: 'board-loop', opts: {},
    base: (d) => { d.panels.board.data.reason = 'no issue to pick'; },
    rows: (body) => byKey(body.querySelectorAll('.board-state > *, [data-figure="limit"] > :not(.board-meter):not([hidden]), .board-acts > button'),
      (n) => `${n.parentElement.classList[0]}>${n.dataset.act || `${n.tagName}.${n.className}`}`),
    title: (row) => (row.matches('.board-state > .board-from') ? row : null),
    untitled: (row) => !row.matches('.board-state > .board-from'),
    // Bug it catches: the bar was drawn anew at each refresh, so the button the owner was on lost the focus.
    // Bug it catches too: Stop now was drawn anew when the count of cards it sends back changed (review [] after one).
    rename: (d) => { const b = d.panels.board.data; b.reason += RENAMED; b.limit.pct = 61; d.panels.health.data.limits[0].pct = 61; b.review = []; },
    renamed: (body) => [[body.querySelector('[data-figure="limit"] > .board-value'), '61%'], [body.querySelector('.board-acts > [data-act="stop"]'), 'Stop now and requeue 1 card']],
    churn: (d) => { const b = d.panels.board.data; b.reason = null; b.guard.missing = true; },
    gone: ['board-state>SPAN.board-from'], came: ['board-ctl>SPAN.board-from'] },
  // Push and tests: its rows are the push actions (by data-push), the check runs (by project), each run's lanes (by
  // name) and the last full run's failed cases (by name).
  { id: 'board-push', opts: {},
    base: (d) => {
      const b = d.panels.board.data;
      b.unpushed = [{ card: 'c5-7', issue: 7 }, { card: 'c6-8', issue: 8 }];
      b.landingPr = { number: 99, cards: 2, url: 'https://github.com/example/sample/pull/99' };
      b.checkRuns = [{ repo: 'sample', name: 'suite', sha: 'abc1234', started: d.updatedAt, ended: null, done: 2, all: 3, counts: { passed: 1, failed: 1, running: 1 },
        lanes: [{ name: 'lint', state: 'failed', sec: 3 }, { name: 'unit', state: 'passed', sec: 9 }, { name: 'e2e', state: 'running', started: d.updatedAt }] },
      { repo: 'widgetshop', error: 'its record was not read' }];
      b.fullTest = { command: true, why: null, running: null, last: { time: d.updatedAt, id: '0123456789ab', kind: 'run', push: true, sha: 'abc1234def', state: 'failed', exit: 1, pushed: null,
        cases: ['t_one', 't_two', 't_three'].map((c) => ({ case: c, verdict: 'fix', issue: 10 })) } };
    },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.board-push .board-ctl[data-push]'), (n) => `push:${n.dataset.push}`),
      ...byKey(body.querySelectorAll('.board-checkrun'), (n) => `run:${n.dataset.repo}`),
      ...byKey(body.querySelectorAll('.board-check-list > li'), (n) => `lane:${n.closest('.board-checkrun').dataset.repo}:${n.dataset.lane}`),
      ...byKey(body.querySelectorAll('.failed-file'), (n) => `case:${n.dataset.file}`)]),
    title: (row) => (row.matches('.board-checkrun') ? row.querySelector(':scope > .board-check-head > .board-value, :scope > .warn-note') : null),
    untitled: (row) => row.matches('.board-ctl, .board-check-list > li, .failed-file'),
    // Bug it catches: a new landed card, a lane's new state or a case's new verdict drew the push actions and every
    // check run anew. A lane or a case is its name (one renamed is another row), so the run's name is what is renamed.
    rename: (d) => {
      const b = d.panels.board.data;
      b.unpushed.push({ card: 'c7-9', issue: 9 });
      b.checkRuns[0].name += RENAMED; b.checkRuns[1].error += RENAMED;
      b.checkRuns[0].lanes[2] = { name: 'e2e', state: 'passed', sec: 4 };
      b.fullTest.last.cases[1] = { case: 't_two', verdict: 'fix', issue: 12 };
    },
    renamed: (body) => [[body.querySelector('[data-push="landed"] > .board-value'), '3 landed, not pushed'], [body.querySelector('.board-check-list > li[data-lane="e2e"] .chip-ok'), 'passed'],
      [body.querySelector('.failed-file[data-file="t_two"] .failed-fix-link'), 'Fix card #12']],
    // Bug it catches too: a third landed card drew the landed cards anew (each was put in place as one part of its row).
    parts: (row) => [row.querySelector(':scope > [data-act="push-landed"]'), row.querySelector(':scope > [data-act="push-now"]'),
      ...row.querySelectorAll(':scope > .board-push-list > .board-push-item, :scope > .board-check-lanes')].filter(Boolean),
    // Bug it catches too (F1 of #1936's review): the first lane and the first failed case pass. Lanes and cases were
    // told apart by their place, so lint's row showed unit, unit's showed e2e, and e2e's row (still there) was taken out.
    churn: (d) => {
      const b = d.panels.board.data;
      delete b.landingPr; b.checkRuns.push({ repo: 'shop2', error: 'not read' });
      b.checkRuns[0].lanes.shift(); b.fullTest.last.cases.shift();
    },
    gone: ['push:merge', 'lane:sample:lint', 'case:t_one'], came: ['run:shop2'] },
  // Held and queued issues: the cards of Held and Queue (by column and issue), each open parent's row and its parts.
  { id: 'board', opts: {},
    base: (d) => {
      d.panels.board.data.open = { count: 6, split: { queued: 3, you: 1, labelOrRule: 1, landed: 0, belt: 2 }, held: [],
        umbrellas: [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }] };
    },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.board-col .bcard'), (n) => `${n.dataset.col}:${n.dataset.issue}`),
      ...byKey(body.querySelectorAll('.board-parent'), (n) => `parent:${n.dataset.issue}`),
      ...byKey(body.querySelectorAll('.board-part'), (n) => `part:${n.dataset.part}`)]),
    title: (row) => {
      if (row.matches('.bcard')) return row.querySelector('.bcard-top > .queue-body > .board-title');
      if (row.matches('.board-parent')) return row.querySelector('summary > .board-parent-title');
      return row.querySelector(':scope > .board-part-title');
    },
    // Kept too, with no row of their own above: the filter row and each group of Held (F2 of #1936's review: a
    // replaceChildren on either passed the check).
    kept: (body) => [body.querySelector('.board-viewbar'), body.querySelector('.board-chipbar'), ...body.querySelectorAll('.board-col[data-col="held"] .board-group')],
    // Bug it catches: each refresh drew every card, group and parent anew: a card's buttons and an open fold were lost.
    rename: (d) => {
      const b = d.panels.board.data;
      [...b.held, ...b.queue, ...b.skipped, ...b.open.umbrellas].forEach((x) => { x.title += RENAMED; });
      b.open.count = 9;
    },
    renamed: (body) => [[body.querySelector('[data-filter="status-chip"] .board-chip-text'), 'Status: All (9)']],
    parts: (row) => [row.querySelector(':scope > .row-main .issue'), row.querySelector(':scope > .board-moves'), row.querySelector(':scope > summary')].filter(Boolean),
    churn: (d) => {
      const b = d.panels.board.data;
      b.queue.push(Object.assign(clone(b.queue[2]), { issue: 30, title: 'New one', url: `${P}/30` }));
      b.queue.shift(); b.skipped = [];
      b.open.umbrellas[0].parts = ['#22', '#30'];
    },
    gone: ['queue:20', 'held:23', 'part:#21'], came: ['queue:30', 'part:#30'] },
  // #1937, the Rules tab's three panels (panels/rules.js, put in place by parts/rules-place.js).
  // Presets: a card a preset, by its id; its title is what it does.
  { id: 'rules-presets', opts: { tab: 'rules' },
    base: (d) => { d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [PRESET('solo', 'One card at a time.'), PRESET('night', 'At night.')], skipped: [], here: null }; },
    rows: (body) => byKey(body.querySelectorAll('.pre-card'), (n) => `preset:${n.dataset.preset}`),
    title: (row) => row.querySelector(':scope > .pre-sum'),
    // Bug it catches: each refresh drew the list anew, so it lost its scroll place and the button the owner was on.
    rename: (d) => d.panels.rules.data.presets.presets.forEach((x) => { x.what += RENAMED; }),
    churn: (d) => { const ps = d.panels.rules.data.presets.presets; ps.pop(); ps.push(PRESET('day', 'By day.')); },
    gone: ['preset:night'], came: ['preset:day'] },
  // Rules: a row a rule, by its key. Its label and help are the rule's own words, not the record's: a changed value
  // shows in its controls, and the row, its label and its help stay the nodes they were (bug: each refresh drew every
  // row anew, so an open pick list closed and the focus left the row). A dollar limit has a row only when the record
  // sets it.
  { id: 'rules', opts: { tab: 'rules' },
    base: (d) => { const c = d.panels.rules.data.control; c.rules = { ...c.rules, cardusd: 20 }; },
    rows: (body) => byKey(body.querySelectorAll('.rules-row'), (n) => `rule:${n.dataset.rule}`),
    title: () => null,
    untitled: () => true,
    rename: (d) => { d.panels.rules.data.control.cap = 5; },
    renamed: (body) => [[body.querySelector('[data-rule="cap"] .board-stepper'), /5/]],
    parts: (row) => [row.querySelector(':scope > .rules-key'), row.querySelector(':scope > .rules-key > .board-label')],
    churn: (d) => { const r = d.panels.rules.data.control.rules; delete r.cardusd; r.issueusd = 50; },
    gone: ['rule:cardusd'], came: ['rule:issueusd'] },
  // Model prices: a tile a seat and a line a model that also ran, by seat and by model. A tile's model name is its
  // title; a line's name is in its button, which comes anew when it changed (its press reads the line it was drawn for).
  { id: 'rules-prices', opts: { tab: 'rules' },
    base: (d) => { d.panels.rules.data.prices = clone(PRICES); },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.rules-price-seat'), (n) => `seat:${n.dataset.seat}`),
      ...byKey(body.querySelectorAll('.rules-recent .rules-price-lines > tbody'), (n) => `model:${n.dataset.model}`)]),
    title: (row) => row.querySelector(':scope > .rules-price-seatname'),
    untitled: (row) => row.matches('tbody'),
    // Bug it catches: a new price or name drew every tile and line anew.
    rename: (d) => { const n = d.panels.rules.data.prices.names; Object.keys(n).forEach((k) => { n[k] += RENAMED; }); },
    renamed: (body) => [[body.querySelector('[data-model="claude-sonnet-5-5"] .rules-price-linename'), `Sonnet 5.5${RENAMED}`]],
    parts: (row) => [row.querySelector(':scope > .rules-price-seathead > .board-label'), row.querySelector(':scope > .rules-price-pair')].filter(Boolean),
    churn: (d) => { const p = d.panels.rules.data.prices; p.seen = [p.seen[1], { model: 'gpt-6-astra', sessions: 1, routes: [], as: null }]; },
    gone: ['model:claude-sonnet-4.6'], came: ['model:gpt-6-astra'] },
  // #1938, the Tests page's two panels (parts/tests-rows.js, put in place by parts/rules-place.js).
  // Tests: a row a test file, by its path. New figures show in its cells, and the row, its name button (which may hold
  // the focus) and its CPU cell stay the nodes they were (bug: each refresh drew the whole table anew, so the table
  // flashed, lost its focus and its sideways scroll).
  { id: 'tests', opts: { tab: 'tests' },
    rows: (body) => byKey(body.querySelectorAll('tr.tests-row'), (n) => `file:${n.dataset.file}`),
    title: () => null,
    untitled: () => true,
    rename: (d) => d.panels.tests.data.tests.files.forEach((f) => { f.cpu += 1; }),
    renamed: (body) => [[body.querySelector('tr.tests-row[data-file="conveyor/tests/merge.test.sh"] > td.tests-num'), '13.0s']],
    parts: (row) => [row.querySelector('.tests-name'), row.querySelector(':scope > td.tests-num')],
    churn: (d) => { const fs = d.panels.tests.data.tests.files; fs.push(Object.assign(clone(fs.pop()), { file: 'conveyor/tests/new.test.sh' })); },
    gone: ['file:.claude/scripts/__tests__/x.test.mjs'], came: ['file:conveyor/tests/new.test.sh'] },
  // Test settings: a row a setting, by its key. A changed reason shows in the Files slow on purpose list, and the row
  // and its label stay the nodes they were (bug: each refresh drew the panel anew, so a field lost its focus).
  { id: 'tests-settings', opts: { tab: 'tests' },
    rows: (body) => byKey(body.querySelectorAll('.tests-limits .rules-row'), (n) => `limit:${n.dataset.limit}`),
    title: () => null,
    untitled: () => true,
    rename: (d) => { d.panels.tests.data.tests.settings.files['conveyor/tests/e2e.test.sh'].slowOnPurpose += RENAMED; },
    renamed: (body) => [[body.querySelector('[data-limit="purpose"] .tests-purpose[data-file="conveyor/tests/e2e.test.sh"]'),
      `conveyor/tests/e2e.test.sh · runs the whole loop${RENAMED}`]],
    parts: (row) => [row.querySelector(':scope > .rules-key > .board-label')],
    // Losing the survey hours must not rebuild the fixed hard box or slow file rows.
    least: 2,
    churn: (d) => { delete d.panels.tests.data.tests.settings.survey.hours; },
    gone: ['limit:survey-hour'], came: [] },
  // #1939, the Self-heals page (parts/heals-page.js): Overview & Areas keeps tiles and area cards in place across
  // refreshes (Entries and Docs render lazily on their own subribbon views and are checked below).
  { id: 'selfheals', opts: { tab: 'selfheals' },
    base: selfhealsData,
    rows: (body) => new Map([...byKey(body.querySelectorAll('.sh-area'), (n) => `area:${n.dataset.area}`),
      ...byKey(body.querySelectorAll('.sh-tile'), (n) => `tile:${n.dataset.tile}`)]),
    title: () => null,
    untitled: (row) => row.matches('.sh-area, .sh-tile'),
    kept: (body) => [body.querySelector('.sh-head'), body.querySelector('.sh-tiles'), body.querySelector('.sh-area-group[data-group="below"] .sh-area-grid')],
    rename: (d) => {
      const x = d.panels.declined.data.heals[0];
      x.entries.forEach((e) => { e.finding += RENAMED; });
      x.entries[2].sightings = 2; x.entries[2].seen = d.updatedAt;
    },
    renamed: (body) => [[body.querySelector('.sh-tile[data-tile="seen"] .sh-tile-n'), '1']],
    parts: (row) => [row.querySelector(':scope > .sh-area-batch'), ...row.querySelectorAll(':scope > .sh-pills > .sh-kind')].filter(Boolean),
    churn: (d) => {
      const x = d.panels.declined.data.heals[0];
      // h10 comes to the kept area board: its card counts 3 (bug: an area card set its count at its first draw alone).
      x.entries = [x.entries[0], x.entries[1], HEAL('h9', 'area:engine/review', 'a poll lags'), HEAL('h10', 'area:board', 'a pill lags')];
    },
    churned: (body) => [[body.querySelector('.sh-area[data-area="area:board"] .sh-area-n'), '3 entries']],
    gone: ['area:area:engine/merge'], came: ['area:area:engine/review'] },
  // #1940, part 6: Health, Lanes, Cost, Landed today, Release, Declined findings, Metrics, and Projects and Foremen,
  // each drawn in place by ctx.patch (parts/app-parts.js); the Benchmarks tab in dashboard-view.ct2-bench.test.mjs.
  // Bug it catches for each: each 15 s refresh drew the panel anew, so it flashed, an open fold closed (checks fine,
  // Show output, a card's timeline, a release's changes) and the focus left the row the owner was on.
  // Health: a row is a check's label and its line (dt and dd), by its label. The label is the key: the line is renamed.
  { id: 'health', opts: {},
    rows: (body) => byKey(body.querySelectorAll('dl.checks > dt, dl.checks > dd'), (n) => n.dataset.key),
    title: () => null,
    untitled: () => true,
    kept: (body) => [body.querySelector('[data-key="checks"] > details.checks-fine'), body.querySelector(':scope > details.work-now')],
    rename: (d) => { const x = d.panels.health.data; x.limit.codex.usedPct = 30; x.host.error = 'slow answer'; },
    renamed: (body) => [[body.querySelector('dd[data-key="dd:Codex limit"] > .chip'), '30% used'], [body.querySelector('dd[data-key="dd:buildhost"] > .detail'), 'slow answer']],
    parts: (row) => [row.querySelector(':scope > .chip')].filter(Boolean),
    churn: (d) => { const x = d.panels.health.data; delete x.limit.codex; d.panels.machine.data.projects[0].models.reviewer.cli = 'claude'; if (d.panels.board.data.modelSettings?.reviewer) d.panels.board.data.modelSettings.reviewer.agent = 'claude'; d.panels.belt.data.cards = []; x.records[0].quarantined = [{ line: 4, field: 'step', time: d.updatedAt }]; },
    gone: ['dt:Codex limit', 'dd:Codex limit'], came: ['dt:Records set aside', 'dd:Records set aside'] },
  // Lanes: each row keeps its lane name chip while its reason line changes.
  { id: 'lanes', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.rows > li'), (n) => n.dataset.key),
    title: () => null,
    untitled: () => true,
    rename: (d) => { const r = d.panels.lanes.data.records[0]; r.fast.dirty = 3; r.research.run.topic += RENAMED; },
    renamed: (body) => [[body.querySelector('li[data-key="sample:Fast lane"] > p.reason'), '3 files changed, not committed'],
      [body.querySelector('li[data-key="sample:Research lane"] > p.reason'), /^Working: Compare OCR vendors \(renamed\), last activity /]],
    parts: (row) => [row.querySelector(':scope > .row-main > .chip:first-child')],
    churn: (d) => { const rs = d.panels.lanes.data.records; rs[0].research = null; rs.push({ repo: 'widgetshop', fast: { present: false }, research: null }); },
    gone: ['sample:Research lane'], came: ['widgetshop:Fast lane'] },
  // Cost: a row a card of the last 7 days, by project and card (its Show more box kept with it).
  { id: 'cost', opts: {},
    rows: (body) => byKey(body.querySelectorAll('.card-costs > table.per-card > tbody > tr'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > td > .row-main > .title'),
    rename: (d) => { const c = d.panels.cost.data; c.cards.perCard.forEach((x) => { x.title += RENAMED; }); c.sessions.todayComplete = false; },
    renamed: (body) => [
      [body.querySelector('[data-figure="today"] .session-spend'), /today: \$12\.50 \(the Board did not read every request\)/],
      [body.querySelector('[data-figure="week"] .help-line'), /Dollars at list prices/],
    ],
    parts: (row) => [row.querySelector(':scope > td > .row-main'), row.querySelector(':scope > td > .row-main > .issue')],
    churn: (d) => { const cs = d.panels.cost.data.cards.perCard; cs.push(newCard(cs[0], 'c8-80', 80)); cs.shift(); },
    gone: ['sample/c3-63'], came: ['sample/c8-80'] },
  // Landed today: a row a card, by project and card.
  { id: 'landed', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.rows > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .title'),
    rename: (d) => d.panels.landed.data.cards.forEach((c) => { c.title += RENAMED; }),
    parts: (row) => [row.querySelector(':scope > .row-main'), row.querySelector(':scope > .row-main > .issue')],
    churn: (d) => { const cs = d.panels.landed.data.cards; cs.push(newCard(cs[0], 'c9-90', 90)); cs.splice(1, 1); },
    gone: ['sample/c6-8'], came: ['sample/c9-90'] },
  // Release: a row a project (its title is the project, its key), and a row a change in its fold, by issue and title.
  { id: 'release', opts: {},
    rows: (body) => byKey(body.querySelectorAll('li.release-record, li.release-change'), (n) => (n.matches('.release-record') ? n.dataset.key : `change:${n.dataset.key}`)),
    title: () => null,
    untitled: () => true,
    rename: (d) => { d.panels.release.data.records[0].release.count = 5; },
    renamed: (body) => [[body.querySelector('[data-figure="count"]'), '5 commits since v1.2.0'], [body.querySelector('details.release-changes > summary'), 'Show 5 changes']],
    parts: (row) => [row.querySelector('.release-info > strong'), row.querySelector('details.release-changes'), row.querySelector(':scope > .release-change-title')].filter(Boolean),
    churn: (d) => { const m = d.panels.release.data.records[0].release; m.commits = [m.commits[0], { sha: 'c'.repeat(40), subject: 'feat: New thing (#14)' }]; },
    gone: ['change:|A fix'], came: ['change:14|New thing'] },
  // Declined findings: a row a line, by project and id; its title is the finding.
  { id: 'declined', opts: {},
    base: (d) => { const ls = d.panels.declined.data.lines; ls.push(Object.assign(clone(ls[0]), { id: 'd2', finding: '[P2] c.txt:3 a second one' })); },
    rows: (body) => byKey(body.querySelectorAll(':scope > .declined-picks > li > ul.rows > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .declined-finding'),
    rename: (d) => d.panels.declined.data.lines.forEach((x) => { x.finding += RENAMED; }),
    parts: (row) => [row.querySelector(':scope > .row-main'), row.querySelector(':scope > .row-main > .issue')],
    churn: (d) => { const ls = d.panels.declined.data.lines; ls.push(Object.assign(clone(ls[1]), { id: 'd3' })); ls.shift(); },
    gone: ['sample:d0123456789ab'], came: ['sample:d3'] },
  // Metrics: a row a recent card, by project and card; its title is in its fold's summary, which stays open.
  { id: 'metrics', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > table.recent-cards > tbody > tr'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > td > details > summary > .title'),
    rename: (d) => d.panels.metrics.data.cards.forEach((c) => { c.title += RENAMED; }),
    parts: (row) => [row.querySelector(':scope > td > details.card-detail'), row.querySelector(':scope > td > details > summary')],
    churn: (d) => { const cs = d.panels.metrics.data.cards; cs.push(newCard(cs[0], 'c9-90', 90)); cs.splice(1, 1); },
    gone: ['sample/c0-9'], came: ['sample/c9-90'] },
  // Projects and Foremen: a project's section and a Foreman's row, by project; a project's reason is its title.
  { id: 'machine', opts: {},
    base: (d) => { d.panels.machine.data.projects[0].reason = 'paused to look at a fault'; },
    rows: (body) => byKey(body.querySelectorAll('.projects > li, .foremen > li'), (n) => n.dataset.key),
    title: (row) => (row.matches('.project') ? row.querySelector(':scope > .reason') : null),
    untitled: (row) => row.matches('.foreman'),
    rename: (d) => { const m = d.panels.machine.data; m.projects[0].reason += RENAMED; m.foremen[0].waiting = ['Conveyor: sample: blocked: #14']; },
    renamed: (body) => [[body.querySelector('.foreman-waiting > li'), 'Conveyor: sample: blocked: #14']],
    parts: (row) => [row.querySelector(':scope > .project-head, :scope > .row-main')],
    churn: (d) => { const m = d.panels.machine.data; m.repos.push('widgetshop'); m.projects.push(Object.assign(clone(m.projects[0]), { repo: 'widgetshop' })); m.foremen = []; },
    gone: ['foreman:sample'], came: ['project:widgetshop'] },
];

// Each call of replaceChildren from now on on a node on the page: the node it was called on. A node the draw is still
// making (off the page: the Rules part sets its long texts as parts before it puts a part that changed in) is not
// drawn again by the call, and may then be put in a kept row as that row's new part.
function spy(w) {
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) { if (this.isConnected) on.push(this); return own.apply(this, a); };
  return on;
}
const where = (n) => (n.dataset && n.dataset.key) || n.className || n.tagName;

function checkInPlace(p) {
  const panelId = p.panel || p.id;
  const w = v2(p.opts), data = full();
  expand(w, panelId);  // collapsed, a panel is not drawn until it opens
  if (p.base) p.base(data);
  deliver(w, data);
  const body = shown(w, panelId).querySelector(':scope > .panel-body'), was = p.rows(body);
  assert.ok(was.size >= (p.least || 2) && p.gone.every((k) => was.has(k)), `${p.id} draws ${p.least || 2} rows or more, ${p.gone} among them: ${[...was.keys()].join(', ')}`);
  // A row with no title of its own (a label, a figure or a button: the panel's untitled) is checked as the node it was.
  const titles = new Map([...was].map(([k, row]) => {
    const t = p.title(row);
    assert.ok(t || (p.untitled && p.untitled(row)), `${p.id}: the row ${k} has its title`);
    return [k, t ? [t, t.textContent] : null];
  }));
  const parts = new Map([...was].map(([k, row]) => [k, p.parts ? p.parts(row) : []]));
  const kept = p.kept ? p.kept(body) : [];
  assert.ok(!p.kept || (kept.length >= 2 && kept.every(Boolean)), `${p.id}: the kept boxes (the filter row, a Held group) are drawn:${kept.map((n) => n && where(n)).join(', ')}`);

  // The same rows with new values: each row and its title is the node it was, with the new text.
  const renamed = clone(data);
  p.rename(renamed);
  const calls = spy(w);
  next(w, renamed);
  const now = p.rows(body);
  assert.deepEqual([...now.keys()], [...was.keys()], `${p.id}: the same rows`);
  for (const [k, row] of was) {
    assert.equal(now.get(k), row, `${p.id}: the row ${k} is the node it was`);
    if (titles.get(k)) {
      const [node, text] = titles.get(k);
      assert.equal(p.title(row), node, `${p.id}: the title of ${k} is the node it was`);
      assert.equal(node.textContent, text + RENAMED, `${p.id}: the row ${k} shows its new title`);
    }
    for (const n of parts.get(k)) assert.ok(row.contains(n), `${p.id}: the part ${n.outerHTML.slice(0, 80)} of ${k} is the node it was`);
  }
  for (const [node, text] of p.renamed ? p.renamed(body) : []) {
    assert.ok(node, `${p.id}: the part that shows ${text} is drawn`);
    if (text instanceof RegExp) assert.match(factText(node), text, `${p.id}: the new text is shown in place`);
    else assert.equal(factText(node), text, `${p.id}: the new text is shown in place`);
  }
  // The body, a kept row and every node inside a kept row: a refresh calls replaceChildren on none of them. The one
  // exception is the title node itself in this refresh, where each title's text changed (checked above): v2 draws it
  // again through the shared text part (ctx.text.fill, a code span for text in backticks), in the same node. In the
  // churn below no title changes, so no title is left out there.
  const inKept = (n) => n === body || [...was.values(), ...kept].some((row) => row.contains(n));
  const retitled = new Set([...titles.values()].filter(Boolean).map(([node]) => node));
  assert.deepEqual(calls.filter((n) => inKept(n) && !retitled.has(n)).map(where), [], `${p.id}: no replaceChildren on the body, a kept row or a part of one`);

  // One row leaves and one comes: only those two change; every other row is the node it was.
  const churned = clone(renamed);
  p.churn(churned);
  calls.length = 0;
  // A node taken off the page and put back in the same refresh is moved (bug: a lane that came was put at the end of
  // the labels and then moved to its place, so the labels after it were detached and put in again).
  const moves = new w.MutationObserver(() => {});
  moves.observe(body, { childList: true, subtree: true });
  next(w, churned);
  const moved = moves.takeRecords().flatMap((m) => Array.from(m.removedNodes)).filter((n) => n.isConnected);
  assert.deepEqual(moved.map(where), [], `${p.id}: no node is moved when rows come and leave`);
  const after = p.rows(body);
  const keys = [...after.keys()];
  assert.deepEqual(keys.filter((k) => !was.has(k)).sort(), [...p.came].sort(), `${p.id}: only the rows ${p.came} that came are added: ${keys.join(', ')}`);
  assert.deepEqual([...was.keys()].filter((k) => !after.has(k)).sort(), [...p.gone].sort(), `${p.id}: only the rows ${p.gone} that left are taken out: ${keys.join(', ')}`);
  for (const [k, row] of after) if (was.has(k)) assert.equal(row, was.get(k), `${p.id}: the row ${k} is the node it was`);
  // A kept row whose own values the churn changed (churned: its part and the text it shows now) shows them in place.
  for (const [node, text] of p.churned ? p.churned(body) : []) assert.equal(node && node.textContent, text, `${p.id}: a kept row shows its new text ${text} in place`);
  assert.deepEqual(calls.filter(inKept).map(where), [], `${p.id}: no replaceChildren on the body, a kept row or a part of one`);
}

for (const p of PANELS) {
  test(`${p.id}: a refresh changes each kept row's text in place, and adds and takes out only the rows that came or left`, () => checkInPlace(p));
}

// Bug it catches (#3667): with Entries in its own subribbon pane, a refresh could rebuild .sh-entries .sh-row nodes
// or call replaceChildren on kept containers instead of updating rows in place.
test('selfheals-entries: a refresh changes each kept entry row\'s text in place, and adds and takes out only the rows that came or left', () => {
  checkInPlace({
    id: 'selfheals-entries',
    panel: 'selfheals',
    opts: { query: '?tab=selfheals&view=entries' },
    base: selfhealsData,
    rows: (body) => byKey(body.querySelectorAll('.sh-entries .sh-row'), (n) => `row:${n.dataset.key}`),
    title: (row) => row.querySelector(':scope > .sh-row-main > button.sh-open'),
    kept: (body) => [body.querySelector('.sh-head'), body.querySelector('.sh-chips'), body.querySelector('.sh-rows')],
    rename: (d) => {
      const x = d.panels.declined.data.heals[0];
      x.entries.forEach((e) => { e.finding += RENAMED; });
      x.entries[2].sightings = 2; x.entries[2].seen = d.updatedAt;
    },
    renamed: (body) => [[body.querySelector('.sh-row[data-key="sample:h3"] .sh-seen .fact-n'), '2×'],
      [body.querySelector('.sh-chip[data-kind="all"] .sh-chip-n'), '3']],
    parts: (row) => [row.querySelector(':scope > .sh-check')].filter(Boolean),
    churn: (d) => {
      const x = d.panels.declined.data.heals[0];
      x.entries = [x.entries[0], x.entries[1], HEAL('h9', 'area:engine/review', 'a poll lags'), HEAL('h10', 'area:board', 'a pill lags')];
    },
    gone: ['row:sample:h3'],
    came: ['row:sample:h9', 'row:sample:h10'],
  });
});

// Bug it catches (#3654): with the Docs sub-tab rendered lazily (#3637), a refresh while Docs is active could rebuild
// .sh-docs .sh-doc rows or call replaceChildren on kept nodes instead of updating titles and churning rows in place.
test('selfheals-docs: a refresh changes each kept Docs row\'s text in place, and adds and takes out only the rows that came or left', () => {
  checkInPlace({
    id: 'selfheals-docs',
    panel: 'selfheals',
    opts: { query: '?tab=selfheals&list=docs' },
    base: selfhealsData,
    rows: (body) => byKey(body.querySelectorAll('.sh-docs .sh-doc'), (n) => `doc:${n.dataset.key}`),
    title: (row) => row.querySelector(':scope > .sh-row-main > .sh-open > .sh-row-title'),
    kept: (body) => [body.querySelector('.sh-head'), body.querySelector('.sh-docs'), body.querySelector('.sh-docs-area[data-area="area:docs"]')],
    rename: (d) => { d.panels.declined.data.heals[0].docs.entries.forEach((e) => { e.finding += RENAMED; }); },
    parts: (row) => [row.querySelector(':scope > .sh-doc-pick > .sh-check'), row.querySelector(':scope > .sh-row-main')].filter(Boolean),
    churn: (d) => {
      const x = d.panels.declined.data.heals[0];
      x.docs.entries = [x.docs.entries[0], HEAL('d3', 'area:docs', 'the readme lags')];
    },
    gone: ['doc:sample:d2'],
    came: ['doc:sample:d3'],
  });
});

// holdPlace() and putPlace() (#1915) scrolled the page by what a panel moved, as each round drew the panels anew. With
// every panel changed in place they are gone: a round keeps each panel, its body and its rows as the nodes they were,
// and the Board never scrolls the page. A view of v2 shows one or two panels (parts/ct-shell-rules.js), so the reader
// is put in the last panel the view shows, not in a seventh panel below Belt as on the old Board's grid.
const GROWN = 'Grown card for the identity test';
// jsdom lays nothing out, so a move of a row could not be seen and a scroll back would be 0 px. Here a panel's top is
// 200 px down the page; it is 100 px high, Belt 200 px more once it shows
// the GROWN card, and Health 20 px more a check row. Each Health check row is 20 px high, the n-th 20 + 20n px below
// Health's top, so a warning put in above a check moves that check down. The page scroll is w.y (scrollY); each
// scrollBy or scrollTo of the Board is kept in w.scrolls.
const CHECK_PX = 20;
function laidOut(w) {
  w.y = 0;
  w.scrolls = [];
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => w.y });
  w.scrollBy = (o) => { w.scrolls.push(clone(o)); w.y += o.top; };
  w.scrollTo = (...a) => { w.scrolls.push(clone(a)); };
  const own = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    const p = this.closest('#grid > .panel');
    if (!p) return own.call(this);
    const top = 200 - w.y;
    const checks = Array.from(p.querySelectorAll('[data-check]'));
    const at = checks.indexOf(this);
    if (at >= 0) return { left: 0, right: 300, width: 300, top: top + CHECK_PX * (at + 1), bottom: top + CHECK_PX * (at + 2), height: CHECK_PX };
    const height = this === p ? 100 + checks.length * CHECK_PX + (p.dataset.panel === 'belt' && p.textContent.includes(GROWN) ? 200 : 0) : 0;
    return { left: 0, right: 300, width: 300, top, bottom: top + height, height };
  };
}
// The page top of each Health check row, by its label.
const checkTops = (w) => new Map(Array.from(panel(w, 'health').querySelectorAll('[data-check]')).map((el) => [el.dataset.check, el.getBoundingClientRect().top + w.y]));
// The panels the view shows: v2 keeps every panel in #grid and hides those of other views with data-ct-off (ct-shell.js).
const shownPanels = (w) => Array.from(w.document.getElementById('grid').children).filter((el) => !el.hidden && !el.hasAttribute('data-ct-off'));
// Belt's part with the GROWN card added: Belt is drawn taller.
function grown() {
  const part = clone(full().panels.belt);
  part.data.cards.push(Object.assign(newCard(part.data.cards[1], 'c9-99', 99), { title: GROWN }));
  return part;
}
// The page laid out by the stub, scrolled down to 50 px into the last panel the view shows; Belt's body scrolled 120 px
// inside, Health's checks fine fold open. The nodes the round must keep: each shown panel and Belt and Health (drawn in
// another view of v2 too), each with its body, Belt's cards and Health's checks.
function scrolledDown(w) {
  laidOut(w);
  w.relayout();
  const read = shownPanels(w).pop();
  w.y = read.getBoundingClientRect().top + 50;
  const body = panel(w, 'belt').querySelector(':scope > .panel-body');
  let inner = 120;
  Object.defineProperty(body, 'scrollTop', { configurable: true, get: () => inner, set: (v) => { inner = v; } });
  const health = panel(w, 'health');
  health.querySelector('details.checks-fine').open = true;
  const nodes = [...new Set([...shownPanels(w), panel(w, 'belt'), health])].flatMap((el) => [el, el.querySelector(':scope > .panel-body')])
    .concat(Array.from(panel(w, 'belt').querySelectorAll('ul.belt > li')), Array.from(health.querySelectorAll('[data-check]')));
  return { y: w.y, read, body, nodes, health };
}
// What a round with Belt grown must leave: the GROWN card shown, every node kept, no scroll, the inner scroll and the
// open fold as they were. said: the round, for the failure text.
function keeps(w, was, said) {
  frames(w);
  if (!panel(w, 'belt').hasAttribute('data-ct-off')) assert.ok(panel(w, 'belt').textContent.includes(GROWN), `${said}: the new card shows`);
  const lost = was.nodes.filter((n) => !n.isConnected).map((n) => n.dataset.panel || n.dataset.key || n.dataset.check || n.className);
  assert.deepEqual(lost, [], `${said}: each panel, its body and its rows are the nodes they were`);
  assert.deepEqual(w.scrolls, [], `${said}: the Board does not scroll the page`);
  assert.equal(w.y, was.y, `${said}: the page stays where the reader scrolled it`);
  assert.equal(was.body.scrollTop, 120, `${said}: Belt's inner scroll stays`);
  assert.ok(was.health.querySelector('details.checks-fine').open, `${said}: Health's checks fine fold stays open`);
}
// The feed open, its first snapshot drawn, and w.relayout drawing it again for scrolledDown().
function fed(w) {
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frames(w);
  w.relayout = () => { es.emit('snapshot', full()); frames(w); };
  return es;
}

// Bug it catches: a live update that grew Belt made putPlace() scroll the page by 200 px; a second round within 500 ms,
// or one during a touch or a wheel, was left to the scroll guard. (Keep-place cases: a live update that grows a panel
// above; the page left at the top; a round during a touch scroll; the Board's own scroll.)
test('a live update that grows Belt keeps every panel node and does not scroll the page', () => {
  const w = v2({ feed: true, width: 600 }), es = fed(w);
  const was = scrolledDown(w);
  es.emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  keeps(w, was, 'feed event: Belt grown');
});

// Bug it catches: the polled refresh drew the whole snapshot and putPlace() scrolled the page by what Belt grew, also
// when the Stale banner above the grid went away in the same round. (Keep-place cases: a polled refresh that grows a
// panel above; a polled refresh that keeps an inner scroll.)
test('a polled refresh that grows Belt and ends the Stale banner keeps every panel node and does not scroll the page', () => {
  const w = v2({ width: 600 });
  deliver(w, full());
  frames(w);
  w.relayout = () => { next(w, full()); frames(w); };
  const was = scrolledDown(w);
  tick(w, 400000);
  assert.equal(w.document.getElementById('banner').hidden, false, 'the data is old: the Stale banner shows');
  const snap = full(w.clock); snap.panels.belt = grown();
  next(w, snap);
  assert.equal(w.document.getElementById('banner').hidden, true, 'the fresh data takes the banner away');
  keeps(w, was, 'polled refresh: Belt grown, Stale ended');
});

// Bug it catches: the page shown again drew what changed while hidden and putPlace() scrolled it, by Belt's growth or
// by the move of a Health check under a new warning. (Keep-place cases: the page shown again; the Health check read
// under the head; the Health check read with Health's top on screen; a Health warning with On the belt beside it.)
test('the page shown again after Belt grows and Health adds a warning keeps every panel node and does not scroll the page', () => {
  // System's Health Status view: Health is the panel it shows (parts/ct-shell-rules.js SUBS.telemetry). list
  // undefined keeps every panel loaded (boot()'s LIST), as Belt must grow here.
  const w = telemetryPage('health', { list: undefined, feed: true, width: 600 }), es = fed(w);
  const was = scrolledDown(w);
  // Bug it catches (F1 of #2858's review): the default On the Belt view hides Health, so the reader sat on a check of a
  // hidden panel, and a scroll correction that runs only while Health shows passed.
  assert.ok(was.read === was.health && !was.health.hasAttribute('data-ct-off'), `the reader is in Health, shown: ${shownPanels(w).map((el) => el.dataset.panel)}`);
  const tops = checkTops(w);
  // The reader reads Health's last check, at the top of the window: a scroll correction that runs only while the reader
  // is on a Health check (bug: the reader left 50 px into the last shown panel never reached one) would show here.
  const [readCheck, readTop] = [...tops].pop();
  w.y = readTop - 10;
  was.y = w.y;
  seen(w, false);
  es.emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  const health = clone(full().panels.health);
  health.data.pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '$HOME/.conveyor/plugin-bugs.md', url: 'plugin-bugs/sample.md' }];
  es.emit('panel', { id: 'health', part: health, updatedAt: full().updatedAt });
  assert.ok(!panel(w, 'belt').textContent.includes(GROWN), 'a hidden page draws nothing');
  seen(w, true);
  assert.ok(was.health.querySelector('[data-check="Plugin problems"]'), 'the new Health warning shows');
  // The warning moved a check the reader could read down the page: a scroll by that move would show in w.scrolls.
  const now = checkTops(w), movedChecks = [...tops].filter(([k, t]) => now.has(k) && now.get(k) !== t).map(([k]) => k);
  assert.ok(movedChecks.includes(readCheck), `the Health check read (${readCheck}) moves under the new warning: ${movedChecks.join(' | ')}`);
  keeps(w, was, 'shown again: Belt grown, Health warning added, a Health check read');
  assert.ok(!panel(w, 'belt').textContent.includes(GROWN), 'hidden Belt skips redraw while data-ct-off');
  assert.ok(shown(w, 'belt').textContent.includes(GROWN), 'reopening Belt draws the new card immediately');
});

// Bug it catches: a refresh that changed the values of every panel at once moved the page or closed an open fold: only
// a panel drawn anew loses its place, and holdPlace() and putPlace() (#1915) are gone, so nothing puts the page back.
// Each part of the snapshot changes (each panel's rename above, the Rules part's issues for All open issues and Queue
// forecast, which have no rename, and Bench's presets) and Belt grows.
test('a polled refresh that changes the values of every panel keeps the page scroll and the open fold, with nothing to put them back', () => {
  const w = v2({ width: 600 }), data = full();
  const overview = coreOf(w).idsOf('overview').map((id) => panel(w, id));
  overview.forEach((el) => expand(w, el.dataset.panel));  // collapsed, a panel is not drawn until it opens
  PANELS.forEach((p) => p.base && p.base(data));
  data.panels.rules.data.open.issues = [20, 21, 22].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: ['P2'], created: '2026-11-01T00:00:00Z' }));
  deliver(w, data);
  frames(w);
  w.relayout = () => { next(w, data); frames(w); };
  const was = scrolledDown(w);
  const liveIds = overview.filter((el) => !el.hasAttribute('data-ct-off') || el.dataset.panel === 'health').map((el) => el.dataset.panel);
  const texts = new Map(liveIds.map((id) => [id, panel(w, id).textContent]));
  const changed = clone(data);
  PANELS.forEach((p) => p.rename(changed));
  const rules = changed.panels.rules.data;
  [...rules.held, ...rules.queue, ...rules.skipped, ...rules.open.issues].forEach((x) => { x.title += RENAMED; });
  changed.panels.bench.data.bench.presets.push(100);
  const belt = changed.panels.belt.data.cards;
  belt.push(Object.assign(newCard(belt[1], 'c9-99', 99), { title: GROWN }));
  const same = Object.keys(data.panels).filter((id) => JSON.stringify(data.panels[id]) === JSON.stringify(changed.panels[id]));
  assert.deepEqual(same, [], 'each part of the snapshot has changed values');
  next(w, changed);
  keeps(w, was, 'polled refresh: every panel changed');
  const unchanged = [...texts].filter(([id, text]) => panel(w, id).textContent === text).map(([id]) => id);
  assert.deepEqual(unchanged, [], 'each shown Overview panel (and Health via keepHealth) shows its new values');
  for (const id of ['board-push', 'rules-issues', 'rules-produce', 'landed']) {
    assert.equal(Number(panel(w, id).dataset.renders || 0), 0, `${id} skips redraw while hidden under data-ct-off`);
    assert.ok(shown(w, id).textContent.includes(RENAMED), `${id} shows its new values immediately on reopen`);
  }
});
// ---- Belt's inner scroll through a round that takes its first card off. Belt starts with seven cards, more than its
// own length of five (rows in panels/belt.js; v2's layout is fixed, with no saved length), so arrange() cuts its body
// to a box height (a maxHeight in px) before and after the round; its content is 65 px a card, and the scroll it can
// have is the content less the box. Before the round the box is 300 px, with room for 155 px, the reader's 120 px
// among them. The round takes a card off: in the old box there is room for 90 px only, so the browser cuts the scroll
// to 90 as the draws end; arrange() then writes its own cut (48 px, as jsdom lays no row out: a value other than the
// box's 300px, so it is written, #1972), and the scroll fits again. A write of no maxHeight leaves the body uncut, with
// no scroll at all: room comes back only from a cut arrange() really writes (bug: a stub that took any write, an empty
// one too, as a cut passed with no cut written).
const CARD_PX = 65;
function clamped(w) {
  const p = panel(w, 'belt'), body = p.querySelector(':scope > .panel-body');
  const content = () => p.querySelectorAll('ul.belt > li').length * CARD_PX;
  let box = 300, inner = 0;
  const room = () => Math.max(0, content() - (box === null ? content() : box));
  // As a browser does, a scroll past the room there is now is cut to it, and stays cut.
  const cut = (v) => { inner = Math.min(Math.max(0, v), room()); return inner; };
  Object.defineProperty(body, 'scrollTop', { configurable: true, get: () => cut(inner), set: (v) => { cut(v); } });
  const style = body.style;
  let max = '300px';
  Object.defineProperty(style, 'maxHeight', { configurable: true, get: () => max, set: (v) => {
    max = String(v);
    const px = /^(\d+(?:\.\d+)?)px$/.exec(max);
    assert.ok(px || max === '', `Belt's maxHeight is a px value or none: ${max}`);
    box = px ? Number(px[1]) : null;
  } });
  body.scrollTop = 120;
  assert.equal(body.scrollTop, 120, 'the reader scrolled 120 px inside Belt');
  return body;
}
// Belt's part with seven cards: over its length of five, arrange() cuts Belt before and after the round.
const SEVEN = 7;
function seven() {
  const part = clone(full().panels.belt), cs = part.data.cards;
  for (let i = cs.length; i < SEVEN; i += 1) cs.push(newCard(cs[1], `c9-9${i}`, 90 + i));
  return part;
}
const withSeven = () => { const snap = full(); snap.panels.belt = seven(); return snap; };
// Belt's part with its first card taken off.
function shrunk() {
  const part = seven();
  part.data.cards.shift();
  return part;
}
// Bug it catches: putInner() put the inner scroll back before arrange() cut Belt's body to its new height, so the
// browser cut it to the room the old box left (90 px here), and nothing put it back once arrange() made room for it again.
const innerRounds = [
  ['a live update', (w) => { const es = w.sources[0]; es.readyState = 1; es.emit('open'); es.emit('snapshot', withSeven()); frames(w); return () => es.emit('panel', { id: 'belt', part: shrunk(), updatedAt: full().updatedAt }); }, { feed: true }],
  ['a polled refresh', (w) => { deliver(w, withSeven()); frames(w); return () => { const snap = full(); snap.panels.belt = shrunk(); next(w, snap); }; }, {}],
  ['the page shown again', (w) => {
    const es = w.sources[0]; es.readyState = 1; es.emit('open'); es.emit('snapshot', withSeven()); frames(w);
    return () => { seen(w, false); es.emit('panel', { id: 'belt', part: shrunk(), updatedAt: full().updatedAt }); seen(w, true); };
  }, { feed: true }],
];
for (const [said, start, opts] of innerRounds) {
  test(`${said} that takes Belt's first card off puts Belt's inner scroll back once arrange() made room for it`, () => {
    const w = v2({ query: '?tab=overview', width: 600, ...opts });
    laidOut(w);
    const round = start(w);
    const body = clamped(w);
    round();
    frames(w);
    assert.equal(panel(w, 'belt').querySelectorAll('ul.belt > li').length, SEVEN - 1, `${said}: the first card left`);
    assert.match(body.style.maxHeight, /^\d+px$/, `${said}: arrange() cut Belt's body to its new height`);
    assert.equal(body.scrollTop, 120, `${said}: Belt's inner scroll is put back after arrange()`);
    assert.deepEqual(w.scrolls, [], `${said}: the Board does not scroll the page`);
  });
}

test('Rules refresh keeps controls, avoids stale clicks and scrolls only by the growth above the first visible row', async () => {
  const w = v2({ query: '?tab=rules&group=spend' }), d = w.document, data = full();
  deliver(w, data);
  const controls = (part) => Array.from(d.querySelectorAll(`${part} :is(button,input,select,textarea,a[href],summary)`));
  const parts = ['.rules-subnav-views', '.rules-summary', '.rules-index', '#panel-rules .rules-row'];
  const before = parts.map(controls);
  const check = (except, added) => parts.forEach((part, i) => {
    const kept = (node) => !except || (node !== added && !except.contains(node));
    const now = controls(part).filter(kept), was = before[i].filter(kept);
    assert.ok(was.length, part);
    assert.equal(now.length, was.length, part);
    was.forEach((node, j) => assert.ok(now[j] === node, `${part} replaced ${node.dataset.act || node.outerHTML.slice(0, 100)}`));
  });
  const guard = d.querySelector('[data-act="guard-90"]'), calls = [];
  assert.equal(guard.getAttribute('aria-pressed'), 'true');
  w.scrollY = 600;
  w.scrollTo = (x, y) => { calls.push([x, y]); w.scrollY = y; };
  d.querySelector('.topbar').getBoundingClientRect = () => ({ bottom: 60 });
  guard.closest('.rules-row').getBoundingClientRect = () => ({ top: -80, bottom: 40 });
  d.querySelector('.rules-row[data-rule="guard5h"]').getBoundingClientRect = () => {
    const top = 640 - w.scrollY + (guard.getAttribute('aria-pressed') === 'true' ? 0 : 37);
    return { top, bottom: top + 90 };
  };
  const live = clone(data);
  live.panels.rules.data.building = 1;
  next(w, live);
  check();
  assert.deepEqual(calls, []);
  const changed = clone(live);
  changed.panels.rules.data.control.guard = 80;
  next(w, changed);
  // The Accounts row shows the same weekly guard: 80 is not one of its presets, so it gains that one choice.
  const added = d.querySelector('[data-rule="claude-guard-pool"] [data-act="policy-guard-80"]');
  assert.equal(added?.getAttribute('aria-pressed'), 'true');
  check(guard.closest('.rules-row'), added);
  assert.equal(guard.getAttribute('aria-pressed'), 'false');
  assert.deepEqual(calls, [[0, 637]]);
  guard.click();
  // The local save redraw shrinks the row above before a feed refresh can hold our place.
  assert.deepEqual(calls, [[0, 637], [0, 600]]);
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'guard', args: ['90'], repo: 'sample' }]);
});

// Bug it catches: put() in parts/rules-place.js read n.outerHTML === f.outerHTML before checking control eligibility,
// serializing excluded nested Rules containers that hold controls even though the fast path always rejects them.
test('rules-place: excluded nested Rules containers skip outerHTML while keeping values, handlers, updates and focus', async () => {
  const w = v2({ query: '?tab=rules&group=spend' }), data = full(), d = w.document;
  data.panels.rules.data.control.rules = { ...data.panels.rules.data.control.rules, cardusd: 20 };
  deliver(w, data);
  const body = panel(w, 'rules').querySelector('.panel-body');
  const spendSet = body.querySelector('section.rules-set[data-set="spend"]');
  const guardRow = body.querySelector('.rules-row[data-rule="guard"]');
  const guard5hRow = body.querySelector('.rules-row[data-rule="guard5h"]');
  const cardUsdRow = body.querySelector('.rules-row[data-rule="cardusd"]');
  const guard5hSel = guard5hRow && guard5hRow.querySelector('select[data-act="guard-5h"]');
  assert.ok(spendSet && guardRow && guard5hRow && cardUsdRow && guard5hSel, 'the Spend rules group, rows and 5-hour guard select are drawn');

  // Focus the 5-hour guard select before the refresh; its row is a nonfocused nested container holding controls.
  guard5hSel.focus();
  assert.equal(d.activeElement, guard5hSel, 'the 5-hour guard select holds focus before the refresh');
  assert.equal(guard5hSel.value, 'off', 'the 5-hour guard select starts at off');

  // Refresh: change guard (nonfocused row with controls) and guard5h (focused select value), leave cardusd unchanged.
  const updated = clone(data);
  updated.panels.rules.data.control.guard = 80;
  updated.panels.rules.data.limit.pct = 52;
  updated.panels.rules.data.control.guard5h = 80;

  // Instrument outerHTML reads only on the watched excluded nested Rules containers (live and fresh copies),
  // rather than asserting a brittle whole-page outerHTML count.
  const outerDesc = Object.getOwnPropertyDescriptor(w.Element.prototype, 'outerHTML');
  assert.ok(outerDesc && outerDesc.get, 'Element.prototype.outerHTML has a getter');
  const watched = new Set([spendSet, guardRow, guard5hRow, cardUsdRow]);
  const watchedSel = 'section.rules-set[data-set="spend"], .rules-row[data-rule="guard"], .rules-row[data-rule="guard5h"], .rules-row[data-rule="cardusd"]';
  const serialized = [];
  Object.defineProperty(w.Element.prototype, 'outerHTML', {
    configurable: true,
    enumerable: outerDesc.enumerable,
    get() {
      if (watched.has(this) || this.matches(watchedSel)) {
        serialized.push(`${this.isConnected ? 'live' : 'fresh'}:${this.dataset.rule || this.dataset.set}`);
      }
      return outerDesc.get.call(this);
    },
    set: outerDesc.set,
  });
  try {
    next(w, updated);
  } finally {
    Object.defineProperty(w.Element.prototype, 'outerHTML', outerDesc);
  }

  assert.deepEqual(serialized, [], 'excluded nested Rules containers with controls do not read outerHTML');
  assert.equal(body.querySelector('section.rules-set[data-set="spend"]'), spendSet, 'the Spend section keeps its node');
  assert.equal(body.querySelector('.rules-row[data-rule="guard"]'), guardRow, 'the weekly guard row keeps its node');
  assert.equal(body.querySelector('.rules-row[data-rule="guard5h"]'), guard5hRow, 'the 5-hour guard row keeps its node');
  assert.equal(body.querySelector('.rules-row[data-rule="cardusd"]'), cardUsdRow, 'the unchanged dollar limit row keeps its node');

  // Focus, node identity, and updated control values survive reconciliation; descendant updates appear.
  assert.equal(d.activeElement, guard5hSel, 'focus stays on the 5-hour guard select node');
  assert.equal(guard5hRow.querySelector('select[data-act="guard-5h"]'), guard5hSel, 'the focused select keeps its node');
  assert.equal(guard5hSel.value, '80', 'the focused select takes its refreshed control value');
  assert.equal(guardRow.querySelector('[data-act="guard-80"]').getAttribute('aria-pressed'), 'true', 'the 80% guard button shows its refreshed state');
  assert.equal(guardRow.querySelector('[data-act="guard-90"]').getAttribute('aria-pressed'), 'false', 'the 90% guard button clears its old pressed state');
  assert.match(factText(guardRow), /Used\s*52%/, 'the weekly guard row shows its updated descendant reading');

  // Handler freshness: clicking 90% would have been a no-op under the old snapshot (guard=90), and changing the kept
  // select runs its carried handler against the current panel state.
  guardRow.querySelector('[data-act="guard-90"]').click();
  await settle();
  guard5hSel.value = '60';
  guard5hSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [
    { action: 'guard', args: ['90'], repo: 'sample' },
    { action: 'guard-5h', args: ['60'], repo: 'sample' },
  ], 'refreshed button and kept select both run fresh handlers');
});

// Bug it catches: footChanged() used one shared signature containing stepAt, so a building or review stepAt tick on
// the Board forced Landed today and Needs you to redraw whole (ctx.redraw -> p.drawn = undefined -> ctx.whole = true).
test('board building/review stepAt updates do not force landed or needs to redraw whole while their own changes do', async () => {
  const d0 = full();
  const w = v2({ feed: true, reducedMotion: true }), es = fed(w);
  const landed = shown(w, 'landed'), needs = panel(w, 'needs');
  await settle();
  const rendersOf = (el) => Number(el.dataset.renders || 0);
  const landedWas = rendersOf(landed), needsWas = rendersOf(needs);
  assert.ok(landedWas >= 1 && needsWas >= 1, 'both landed and needs drew initially');

  // Building and review stepAt ticks alone must not force landed or needs to redraw whole.
  const d1 = clone(d0);
  d1.panels.board.data.building[0].stepAt = new Date(w.clock + 1000).toISOString();
  d1.panels.board.data.review[0].stepAt = new Date(w.clock + 1000).toISOString();
  es.emit('panel', { id: 'board', part: clone(d1.panels.board), updatedAt: new Date(w.clock + 1000).toISOString() });
  frames(w);
  await settle();
  assert.equal(rendersOf(landed), landedWas, 'building/review stepAt update does not force landed to redraw whole');
  assert.equal(rendersOf(needs), needsWas, 'building/review stepAt update does not force needs to redraw whole');

  // A landed footer change redraws landed only, not needs.
  const d2 = clone(d1);
  d2.panels.board.data.landed[0].doneWhen = { items: 2, met: 2, failed: [] };
  es.emit('panel', { id: 'board', part: clone(d2.panels.board), updatedAt: new Date(w.clock + 2000).toISOString() });
  frames(w);
  await settle();
  assert.equal(rendersOf(landed), landedWas + 1, 'landed footer change redraws landed');
  assert.match(landed.textContent, /Done when: 2 of 2 met/, 'landed displays updated Done-when line');
  assert.equal(rendersOf(needs), needsWas, 'landed footer change does not redraw needs');

  // A needs footer change redraws needs only, not landed.
  const d3 = clone(d2);
  d3.panels.board.data.blocked[0].doneWhen = { items: 3, met: 1, failed: ['D2 failed'] };
  es.emit('panel', { id: 'board', part: clone(d3.panels.board), updatedAt: new Date(w.clock + 3000).toISOString() });
  frames(w);
  await settle();
  assert.equal(rendersOf(needs), needsWas + 1, 'needs footer change redraws needs');
  assert.match(needs.textContent, /Done when: 1 of 3 met/, 'needs displays updated Done-when line');
  assert.equal(rendersOf(landed), landedWas + 1, 'needs footer change does not redraw landed');
});

// Bug it catches: holdPlace() or putPlace() left in a file of the Board, or brought back, scrolls the page again at a
// refresh. The names are read from the files, as a function no round calls leaves no behaviour to run.
test('no file of the Board names holdPlace or putPlace', () => {
  const files = fs.readdirSync(VIEW, { recursive: true }).filter((f) => fs.statSync(path.join(VIEW, f)).isFile());
  assert.ok(files.includes(path.join('parts', 'app-feed.js')), `the Board's files are read: ${files.length}`);
  const named = files.filter((f) => /holdPlace|putPlace/.test(fs.readFileSync(path.join(VIEW, f), 'utf8')));
  assert.deepEqual(named, [], 'files under .claude/dashboard/ that name holdPlace or putPlace');
});

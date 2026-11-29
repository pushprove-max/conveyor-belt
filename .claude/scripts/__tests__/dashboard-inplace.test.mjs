// SPDX-License-Identifier: Apache-2.0
// The Board updates a panel in place at each refresh (#1935, part 1 of #1930): the shared setters (parts/app-text.js
// setText, setAttr, toggle) write only a value that differs, and a panel on the list below keeps each row node it
// already has, shows the new text in it, adds and takes out only the rows that came or left, and calls no
// replaceChildren on its body or on a kept row. Bug it catches: each 15 s refresh rebuilt a panel's rows, so the page
// jumped, flashed and lost open folds while the owner read it. Later parts of #1930 add their panels to PANELS.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, deliver, next, full, clone, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const RENAMED = ' (renamed)';

// The setters as app.js hands them to its parts (DASH_APP.core): app.toggleClass is the panels' ctx.toggle.
const setters = (w) => { let app = null; w.DASH_APP.core((a) => { app = a; return {}; }); return app; };

// Bug it catches: a setter that writes the same value again is a change to the page (a mutation) at every refresh:
// a selection in the text is lost and a screen reader reads it again. Each must write only when the value differs.
test('setText, setAttr and toggle change a node only when the value differs', () => {
  const w = boot(), { setText, setAttr, toggleClass } = setters(w), d = w.document;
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
// catches: a kept button acted on the draw it was made in (a Release or a Stop on a run that changed since); a figure
// that counts to its new value counted on a copy off the page, so the page kept its old value; a refresh while the
// owner typed took the field and its text away, or armed Delete lost its arming; the button the owner was on was put
// in anew and the focus fell off it.
test('patch keeps a row and its parts, puts in a control and a counting figure anew, and keeps the field in use and an armed button', () => {
  const w = boot(), { patch } = setters(w), d = w.document, box = d.createElement('ul');
  d.body.append(box);
  const el = (tag, cls, text) => { const n = d.createElement(tag); n.className = cls; n.textContent = text; return n; };
  const draw = (title, counts) => {
    const li = el('li', 'row', ''), num = el('span', 'num', '3');
    li.dataset.key = 'card:1';
    num.tweening = counts;
    li.append(el('span', 'title', title), el('button', 'btn', 'Go'), el('input', 'field', ''), el('button', 'btn btn-quiet', 'Delete'), num);
    return [li];
  };
  patch(box, draw('One', false));
  const row = box.firstElementChild, [title, go, field, del, num] = row.children;
  field.focus(); field.value = 'typed'; field.dispatchEvent(new w.Event('input', { bubbles: true })); del.dataset.armed = '';
  patch(box, draw('Two', true));
  const now = Array.from(row.children);
  assert.equal(box.firstElementChild, row, 'the row is the node it was');
  assert.ok(now[0] === title && title.textContent === 'Two', `the title is the node it was, with its new text: ${row.outerHTML}`);
  assert.ok(now[1] !== go && now[1].textContent === 'Go', 'a button comes anew: its handler acts on this draw');
  assert.ok(now[2] === field && field.value === 'typed' && d.activeElement === field, 'the field in use stays, with its text and the focus');
  assert.equal(now[3], del, 'a button its first click armed stays: its second click acts');
  assert.notEqual(now[4], num, 'a figure that counts to its new value is put in: it counts on its own node');
  now[1].focus();
  patch(box, draw('Three', false));
  assert.ok(row.children[1] !== now[1] && d.activeElement === row.children[1], 'the button the owner was on comes anew with the focus');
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
    parts: (row) => [row.querySelector(':scope > .row-main > .issue'), row.querySelector(':scope > .reviews > li')].filter(Boolean),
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
    rows: (body) => byKey(body.querySelectorAll(['waiting', 'blocked', 'before', 'newKind'].map((g) => `[data-group="${g}"] li[data-key]`).join(', ')), (n) => n.dataset.key),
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
      [body.querySelector('[data-group="blocked"] li > .foreman-note'), /^Foreman: fix card filed · /],
      [body.querySelector('[data-group="before"] li'), /Staff see a blue button\./],
    ],
    parts: (row) => [row.querySelector(':scope > .row-main > .issue'), row.querySelector(':scope > .yes input')].filter(Boolean),
    churn: (d) => { const c = d.panels.needs.data.cards; c.waiting.push(newCard(c.waiting[0], 'c9-90', 90)); c.blocked = []; },
    gone: ['blocked:c2-13'], came: ['waiting:c9-90'] },
  // Its rows are the phone's list of the cards (li, keyed by card) and each lane's labels on the floor (by issue).
  { id: 'belt3d', opts: { tab: 'belt3d', extra: SCENE },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.b3-list > li'), (n) => n.dataset.key), ...byKey(body.querySelectorAll('.b3-nm'), (n) => `lane:${n.dataset.issue}`)]),
    title: (row) => (row.matches('.b3-nm') ? row.lastChild : row.querySelector('.b3-row-title')),
    rename: (d) => { const b = d.panels.belt3d.data; [...b.belt, ...b.needs].forEach((c) => { c.title += RENAMED; }); },
    churn: (d) => { const b = d.panels.belt3d.data.belt; b.push(newCard(b[1], 'c8-80', 80)); b.shift(); },
    gone: ['lane:63', 'card:sample:c3-63'], came: ['lane:80', 'card:widgetshop:c8-80'] },
  // #1936, the Board page's three panels (panels/board.js, its rows put in place by parts/board-rows.js).
  // Pause and stop: its rows are the parts of the loop's state and of the weekly limit, and the bar's buttons. Only the
  // reason has text of its own to rename: the others are labels, a figure or a button, checked as the nodes they were.
  { id: 'board-loop', opts: {},
    base: (d) => { d.panels.board.data.reason = 'no issue to pick'; },
    rows: (body) => byKey(body.querySelectorAll('.board-state > *, [data-figure="limit"] > :not(.board-meter), .board-acts > button'),
      (n) => `${n.parentElement.classList[0]}>${n.dataset.act || `${n.tagName}.${n.className}`}`),
    title: (row) => (row.matches('.board-state > .board-from') ? row : null),
    untitled: (row) => !row.matches('.board-state > .board-from'),
    // Bug it catches: the bar was drawn anew at each refresh, so the button the owner was on lost the focus.
    // Bug it catches too: Stop now was drawn anew when the count of cards it sends back changed (review [] after one).
    rename: (d) => { const b = d.panels.board.data; b.reason += RENAMED; b.limit.pct = 61; b.review = []; },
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
        cases: ['t_one', 't_two', 't_three'].map((c) => ({ case: c, verdict: 'flaky' })) } };
    },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.board-push > .board-ctl'), (n) => `push:${n.dataset.push}`),
      ...byKey(body.querySelectorAll('.board-checkrun'), (n) => `run:${n.dataset.repo}`),
      ...byKey(body.querySelectorAll('.board-check-list > li'), (n) => `lane:${n.closest('.board-checkrun').dataset.repo}:${n.dataset.lane}`),
      ...byKey(body.querySelectorAll('.board-push-case'), (n) => `case:${n.dataset.case}`)]),
    title: (row) => (row.matches('.board-checkrun') ? row.querySelector(':scope > .board-check-head > .board-value, :scope > .warn-note') : null),
    untitled: (row) => row.matches('.board-ctl, .board-check-list > li, .board-push-case'),
    // Bug it catches: a new landed card, a lane's new state or a case's new verdict drew the push actions and every
    // check run anew. A lane or a case is its name (one renamed is another row), so the run's name is what is renamed.
    rename: (d) => {
      const b = d.panels.board.data;
      b.unpushed.push({ card: 'c7-9', issue: 9 });
      b.checkRuns[0].name += RENAMED; b.checkRuns[1].error += RENAMED;
      b.checkRuns[0].lanes[2] = { name: 'e2e', state: 'passed', sec: 4 };
      b.fullTest.last.cases[1] = { case: 't_two', verdict: 'declined', why: 'outside the code' };
    },
    renamed: (body) => [[body.querySelector('[data-push="landed"] > .board-value'), '3 landed, not pushed'], [body.querySelector('.board-check-list > li[data-lane="e2e"]'), /^e2e · passed/],
      [body.querySelector('.board-push-case[data-case="t_two"] > .board-from'), 'declined: outside the code']],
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
    title: (row) => row.querySelector(':scope > .board-title, :scope > summary > .board-parent-title, :scope > .board-part-title'),
    // Kept too, with no row of their own above: the filter row and each group of Held (F2 of #1936's review: a
    // replaceChildren on either passed the check).
    kept: (body) => [body.querySelector('.board-viewbar'), ...body.querySelectorAll('.board-col[data-col="held"] .board-group')],
    // Bug it catches: each refresh drew every card, group and parent anew: a card's buttons and an open fold were lost.
    rename: (d) => {
      const b = d.panels.board.data;
      [...b.held, ...b.queue, ...b.skipped, ...b.open.umbrellas].forEach((x) => { x.title += RENAMED; });
      b.open.count = 9;
    },
    renamed: (body) => [[body.querySelector('.board-split > .board-value'), '9 open']],
    parts: (row) => [row.querySelector(':scope > .row-main > .issue'), row.querySelector(':scope > .board-moves'), row.querySelector(':scope > summary')].filter(Boolean),
    churn: (d) => {
      const b = d.panels.board.data;
      b.queue.push(Object.assign(clone(b.queue[2]), { issue: 30, title: 'New one', url: `${P}/30` }));
      b.queue.shift(); b.skipped = [];
      b.open.umbrellas[0].parts = ['#22', '#30'];
    },
    gone: ['queue:20', 'held:23', 'part:#21'], came: ['queue:30', 'part:#30'] },
  // #1937, the Rules tab's three panels (panels/rules.js, put in place by parts/rules-place.js).
  // Presets: a row a preset, by its id; its title is what it does. Its pick button comes anew with the focus it had
  // (dashboard-view.rules-inplace.test.mjs), as a control kept would act on the draw it was made in.
  { id: 'rules-presets', opts: { tab: 'rules' },
    base: (d) => { d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [PRESET('solo', 'One card at a time.'), PRESET('night', 'At night.')], skipped: [], here: null }; },
    rows: (body) => byKey(body.querySelectorAll('tr.pre-prow'), (n) => `preset:${n.dataset.preset}`),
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
      ...byKey(body.querySelectorAll('.rules-prices > ul.rules-price-lines > li'), (n) => `model:${n.dataset.model}`)]),
    title: (row) => row.querySelector(':scope > .rules-price-seatname'),
    untitled: (row) => row.matches('li'),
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
    renamed: (body) => [[body.querySelector('tr.tests-row[data-file="conveyor/tests/merge.test.sh"] > td.tests-num'), '13.0']],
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
    renamed: (body) => [[body.querySelector('[data-limit="purpose"] li'), `conveyor/tests/e2e.test.sh: runs the whole loop${RENAMED}`]],
    parts: (row) => [row.querySelector(':scope > .rules-key > .board-label')],
    churn: (d) => { const s = d.panels.tests.data.tests.settings; delete s.slowIssues; s.box = { on: true }; },
    gone: ['limit:off-card-runs'], came: ['limit:box'] },
  // #1939, the Self-heals page (parts/heals-page.js): an entry's row by its key, an area card by its area, a tile by
  // its name and a Docs row by its key. An entry row's title is its open button (its level and its finding). Bug it
  // catches: each refresh drew the whole page anew, so it flashed, and the row or the tile the owner was on lost the
  // focus; an open detail panel was drawn again.
  { id: 'selfheals', opts: { tab: 'selfheals' },
    base: (d) => {
      d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
        entries: [HEAL('h1', 'area:board', 'a row waits'), HEAL('h2', 'area:board', 'a label lags'), HEAL('h3', 'area:engine/merge', 'a retry runs')],
        docs: { areas: [], entries: [HEAL('d1', 'area:docs', 'the page omits it'), HEAL('d2', 'area:docs', 'the guide lags')] } }];
    },
    rows: (body) => new Map([...byKey(body.querySelectorAll('.sh-entries .sh-row'), (n) => `row:${n.dataset.key}`),
      ...byKey(body.querySelectorAll('.sh-area'), (n) => `area:${n.dataset.area}`),
      ...byKey(body.querySelectorAll('.sh-tile'), (n) => `tile:${n.dataset.tile}`),
      ...byKey(body.querySelectorAll('.sh-docs .sh-doc'), (n) => `doc:${n.dataset.key}`)]),
    title: (row) => row.querySelector(':scope > .sh-row-main > button.sh-open'),
    untitled: (row) => row.matches('.sh-area, .sh-tile, .sh-doc'),
    kept: (body) => [body.querySelector('.sh-head'), body.querySelector('.sh-tiles'), body.querySelector('.sh-chips'), body.querySelector('.sh-area-grid')],
    rename: (d) => {
      const x = d.panels.declined.data.heals[0];
      [...x.entries, ...x.docs.entries].forEach((e) => { e.finding += RENAMED; });
      // The last row is seen again: more days left keeps it last, as the rows are sorted by days left.
      x.entries[2].sightings = 2; x.entries[2].seen = d.updatedAt;
    },
    renamed: (body) => [[body.querySelector('.sh-tile[data-tile="seen"] .sh-tile-n'), '1'], [body.querySelector('.sh-row[data-key="sample:h3"] .sh-seen'), 'seen 2×'],
      [body.querySelector('.sh-doc[data-key="sample:d2"] .sh-row-title'), /lags \(renamed\)$/], [body.querySelector('.sh-chip[data-kind="all"] .sh-chip-n'), '3']],
    parts: (row) => [row.querySelector(':scope > .sh-check'), row.querySelector(':scope > .sh-area-batch'), ...row.querySelectorAll(':scope > .sh-pills > .sh-kind')].filter(Boolean),
    churn: (d) => {
      const x = d.panels.declined.data.heals[0];
      // h10 comes to the kept area board: its card counts 3 (bug: an area card set its count at its first draw alone).
      x.entries = [x.entries[0], x.entries[1], HEAL('h9', 'area:engine/review', 'a poll lags'), HEAL('h10', 'area:board', 'a pill lags')];
      x.docs.entries = [x.docs.entries[0], HEAL('d3', 'area:docs', 'the readme lags')];
    },
    churned: (body) => [[body.querySelector('.sh-area[data-area="area:board"] .sh-area-n'), '3']],
    gone: ['row:sample:h3', 'area:area:engine/merge', 'doc:sample:d2'], came: ['row:sample:h9', 'row:sample:h10', 'area:area:engine/review', 'doc:sample:d3'] },
  // #1940, part 6: Health, Lanes, Cost, Landed today, Release, Declined findings, Metrics, and Projects and Foremen,
  // each drawn in place by ctx.patch (parts/app-parts.js); the Benchmarks tab in dashboard-view.bench-inplace.test.mjs.
  // Bug it catches for each: each 15 s refresh drew the panel anew, so it flashed, an open fold closed (checks fine,
  // Show output, a card's timeline, a release's changes) and the focus left the row the owner was on.
  // Health: a row is a check's label and its line (dt and dd), by its label. The label is the key: the line is renamed.
  { id: 'health', opts: {},
    rows: (body) => byKey(body.querySelectorAll('dl.checks > dt, dl.checks > dd'), (n) => n.dataset.key),
    title: () => null,
    untitled: () => true,
    kept: (body) => [body.querySelector(':scope > details.checks-fine'), body.querySelector(':scope > details.work-now')],
    rename: (d) => { const x = d.panels.health.data; x.limit.codex.usedPct = 30; x.host.error = 'slow answer'; },
    renamed: (body) => [[body.querySelector('dd[data-key="dd:Codex limit"] > .chip'), '30% used'], [body.querySelector('dd[data-key="dd:buildhost"] > .detail'), 'slow answer']],
    parts: (row) => [row.querySelector(':scope > .chip')].filter(Boolean),
    churn: (d) => { const x = d.panels.health.data; delete x.limit.codex; x.records[0].quarantined = [{ line: 4, field: 'step', time: d.updatedAt }]; },
    gone: ['dt:Codex limit', 'dd:Codex limit'], came: ['dt:Records set aside', 'dd:Records set aside'] },
  // Lanes: a row a lane, by its project and lane; its title is the lane's name, so its lines are renamed.
  { id: 'lanes', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.rows > li'), (n) => n.dataset.key),
    title: () => null,
    untitled: () => true,
    rename: (d) => { const r = d.panels.lanes.data.records[0]; r.fast.dirty = 3; r.research.run.topic += RENAMED; },
    renamed: (body) => [[body.querySelector('li[data-key="sample:Fast lane"] > p.reason'), '3 files changed, not committed'],
      [body.querySelector('li[data-key="sample:Research lane"] > p.reason'), /^Working: Compare OCR vendors \(renamed\), last activity /]],
    parts: (row) => [row.querySelector(':scope > .row-main > .title')],
    churn: (d) => { const rs = d.panels.lanes.data.records; rs[0].research = null; rs.push({ repo: 'widgetshop', fast: { present: false }, research: null }); },
    gone: ['sample:Research lane'], came: ['widgetshop:Fast lane'] },
  // Cost: a row a card of the last 7 days, by project and card (its Show more box kept with it).
  { id: 'cost', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.per-card > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .title'),
    rename: (d) => { const c = d.panels.cost.data; c.cards.perCard.forEach((x) => { x.title += RENAMED; }); c.sessions.todayComplete = false; },
    renamed: (body) => [[Array.from(body.querySelectorAll(':scope > p.foot')).pop(), /today \(the Board did not read every request\)/]],
    parts: (row) => [row.querySelector(':scope > .row-main'), row.querySelector(':scope > .row-main > .issue')],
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
    renamed: (body) => [[body.querySelector('[data-figure="count"]'), '5 changes since'], [body.querySelector('details.release-changes > summary'), 'Show 5 changes']],
    parts: (row) => [row.querySelector(':scope > .row-main > .title'), row.querySelector(':scope > details.release-changes'), row.querySelector(':scope > .release-change-title')].filter(Boolean),
    churn: (d) => { const m = d.panels.release.data.records[0].release; m.commits = [m.commits[0], { sha: 'c'.repeat(40), subject: 'feat: New thing (#14)' }]; },
    gone: ['change:|A fix'], came: ['change:14|New thing'] },
  // Declined findings: a row a line, by project and id; its title is the finding.
  { id: 'declined', opts: {},
    base: (d) => { const ls = d.panels.declined.data.lines; ls.push(Object.assign(clone(ls[0]), { id: 'd2', finding: '[P2] c.txt:3 a second one' })); },
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.rows > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > .row-main > .declined-finding'),
    rename: (d) => d.panels.declined.data.lines.forEach((x) => { x.finding += RENAMED; }),
    parts: (row) => [row.querySelector(':scope > .row-main'), row.querySelector(':scope > .row-main > .issue')],
    churn: (d) => { const ls = d.panels.declined.data.lines; ls.push(Object.assign(clone(ls[1]), { id: 'd3' })); ls.shift(); },
    gone: ['sample:d0123456789ab'], came: ['sample:d3'] },
  // Metrics: a row a recent card, by project and card; its title is in its fold's summary, which stays open.
  { id: 'metrics', opts: {},
    rows: (body) => byKey(body.querySelectorAll(':scope > ul.recent-cards > li'), (n) => n.dataset.key),
    title: (row) => row.querySelector(':scope > details > summary > .title'),
    rename: (d) => d.panels.metrics.data.cards.forEach((c) => { c.title += RENAMED; }),
    parts: (row) => [row.querySelector(':scope > details.card-detail'), row.querySelector(':scope > details > summary')],
    churn: (d) => { const cs = d.panels.metrics.data.cards; cs.push(newCard(cs[0], 'c9-90', 90)); cs.splice(1, 1); },
    gone: ['sample/c0-9'], came: ['sample/c9-90'] },
  // Projects and Foremen: a project's section and a Foreman's row, by project; a project's reason is its title.
  { id: 'machine', opts: { tab: 'rules' },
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

for (const p of PANELS) {
  test(`${p.id}: a refresh changes each kept row's text in place, and adds and takes out only the rows that came or left`, () => {
    const w = boot(p.opts), data = full();
    if (p.base) p.base(data);
    deliver(w, data);
    const body = panel(w, p.id).querySelector('.panel-body'), was = p.rows(body);
    assert.ok(was.size >= 2 && p.gone.every((k) => was.has(k)), `${p.id} draws two rows or more, ${p.gone} among them: ${[...was.keys()].join(', ')}`);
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
      if (text instanceof RegExp) assert.match(node.textContent, text, `${p.id}: the new text is shown in place`);
      else assert.equal(node.textContent, text, `${p.id}: the new text is shown in place`);
    }
    // The body, a kept row and every node inside a kept row: a refresh calls replaceChildren on none of them.
    const inKept = (n) => n === body || [...was.values(), ...kept].some((row) => row.contains(n));
    assert.deepEqual(calls.filter(inKept).map(where), [], `${p.id}: no replaceChildren on the body, a kept row or a part of one`);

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
  });
}

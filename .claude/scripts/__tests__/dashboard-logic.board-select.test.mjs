// SPDX-License-Identifier: Apache-2.0
// Select on the Queue page (parts/board-select.js), with the pinned card ids of parts/board-followups.js (pinIds),
// run as plain data: the page's parts are small stand-ins that keep what is drawn, so a case reads the selection bar
// and the panel's line as text.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8');
// A drawn part: its tag, class and text, and what is put in it.
const node = (tag, cls, text) => ({ tag, className: cls || '', text: text ?? '', kids: [], dataset: {}, attrs: {}, classList: { toggle() {}, add() {} },
  setAttribute(k, v) { this.attrs[k] = v; }, append(...xs) { this.kids.push(...xs); }, prepend(...xs) { this.kids.unshift(...xs); }, addEventListener() {} });
const textOf = (n) => (typeof n === 'string' ? n : [n.text, ...n.kids.map(textOf)].join(''));
const list = (l) => (Array.isArray(l) ? l : []);

// One Board: the parts loaded on one set of shared names, as panels/board.js gives them. d: the project on
// screen (S.d); order: the control record's order. on.hide: the Board's filter hides every card (shape); on.sent:
// what send() was asked; on.switchTo: the project send() puts on screen (the owner picks another one while the batch
// is out); on.refuse: the issue ids send() answers not done.
function board(d, order) {
  const S = { d, ctx: { h: node, chip: (t) => node('span', 'chip', t), setText() {}, renew() {}, tag: (r) => node('span', 'tag', r) }, released: new Set() };
  const on = { hide: false, sent: [], said: [], bar: [], switchTo: null, refuse: [], clicks: {}, wait: null };
  const parts = {};
  const shared = {
    S, num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null), issues: list, ctl: () => ({ order }),
    kinds: () => [], waitsOf: (x) => list(x.waitsFor), waitsOnly: () => false, PART: 'board', DEPENDS_MAX: 10,
    elOf: () => null, shape: (col, xs) => (on.hide ? [] : xs), unshaped: () => ({ held: [], queue: list(S.d.queue) }),
    followups: () => ({ soon: [], held: [] }), heldCardsOf: () => ({ all: [] }), startable: () => true, movesOf: () => ({ mine: false }),
    button: (text, cls, key, title, fn) => Object.assign(node('button', cls, text), { fn }), guarded: (key) => node('button', key),
    rows: (box, xs) => { on.bar = xs; }, say: (x) => on.said.push(x),
    send: (what, ids, cb, repo) => {
      on.sent.push([what, ids, repo]);
      if (on.switchTo) S.d = on.switchTo;
      const ok = !on.refuse.includes(ids[0]);
      if (!ok) S.said = on.kept || { text: 'Not done: refused', repo };  // on.kept: the line say() kept over the refusal
      if (on.wait) { const p = on.wait(what, ids, repo); if (p) return p; }
      return Promise.resolve(ok);
    },
  };
  const fill = (el, t, url) => { el.dataset.url = url; el.append(t); return el; };
  const window = { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, text: { fill, pathsIn: () => [] }, waitLine: { text: 'wait' } } };
  const context = { window, document: { addEventListener() {} } };
  window.DASH_APP.use = (name, ctx) => parts[name](ctx);
  vm.runInNewContext(read('verify-ui.js'), context);
  vm.runInNewContext(read('board-followups.js'), context);
  vm.runInNewContext(read('board-select.js'), context);
  shared.pinIds = parts['board-followups'](shared).pinIds;
  // The Board's .board node, whose press listener selects a row, and the panel el that holds it. A draw is the
  // selection's part of it (selDrawn).
  const b = { addEventListener: (t, fn) => { on.clicks[t] = fn; }, before() {}, querySelectorAll: () => [] };
  const el = { querySelector: (q) => (q === '.board' ? b : null), querySelectorAll: () => [] };
  b.parentElement = el;
  shared.draw = () => sel.selDrawn(el);
  const sel = parts['board-select'](shared);
  shared.draw();
  // Simulate clicking a row's always-on checkbox (.sel-box) inside [data-sel].
  const press = (key) => on.clicks.click({ target: { closest: (q) => (q === '.sel-box' ? { closest: (p) => (p === '[data-sel]' ? { dataset: { sel: key } } : null) } : null) }, preventDefault() {}, stopPropagation() {} });
  const barText = () => on.bar.map(textOf).join('');
  const act = (key) => on.bar[0].kids.find((k) => k.className && k.className.split(' ').includes(key)).fn;
  const btn = (key) => on.bar[0].kids.find((k) => k.className && k.className.split(' ').includes(key));
  return { S, on, press, barText, act, btn, draw: shared.draw };
}

// Bug it catches: a pinned card that waits on an issue (so not among the cards to build next) left the selection when
// the Board's filter hid it: listed() asked pinLive with the filter, so the row was taken as gone from the lists, and
// the bar lost it even after the filter was cleared.
test('selDrawn: a selected pin the filter hides stays selected', () => {
  const pin = { card: 'c-pin', title: 'Card c-pin', priority: 'P2', held: false, waitsFor: [20] };
  const t = board({ repo: 'sample', cards: [pin] }, ['c-pin']);
  t.press('sample:c-pin');
  assert.match(t.barText(), /1 selected/, 'the pin was not selected, so this case tests nothing');
  t.on.hide = true; t.draw();
  t.on.hide = false; t.draw();
  assert.match(t.barText(), /1 selected/, 'the filter dropped the selected pin');
});

// Bug it catches: a batch sent to sample while the owner switched to widgetshop said "Held 2 issues" over widgetshop's
// lists with no project named, and linked a failure's reason to widgetshop's address.
test('run: a batch that ends on another project names the project it went to, and links there', async () => {
  const sample = { repo: 'sample', repoUrl: 'https://github.com/example/sample', queue: [{ issue: 20 }, { issue: 21 }, { issue: 22 }] };
  const t = board(sample, []);
  ['20', '21', '22'].forEach((n) => t.press(`sample:${n}`));
  t.on.switchTo = { repo: 'widgetshop', repoUrl: 'https://github.com/example/widgetshop', queue: [] };
  t.on.refuse = ['22'];
  await t.act('sel-hold')();
  assert.deepEqual(t.on.sent.map(([, , repo]) => repo), ['sample', 'sample', 'sample'], 'each hold went to sample');
  const line = t.on.said.at(-1);
  assert.match(textOf(line), /^sample✓ Held 2 issues: #20, #21\. Not done for #22: refused$/);
  assert.equal(line.kids.find((k) => k.className === 'board-selwhy').dataset.url, sample.repoUrl, 'the reason linked to the project on screen');
});

// Bug it catches: a refusal for sample that say() did not show, as widgetshop's line with its Undo stayed on screen,
// took widgetshop's line ("Done. ...") as the reason sample's issue was not done.
test('run: a refusal whose line another project kept is not given that line as its reason', async () => {
  const sample = { repo: 'sample', repoUrl: 'https://github.com/example/sample', queue: [{ issue: 20 }] };
  const t = board(sample, []);
  t.press('sample:20');
  t.on.refuse = ['20'];
  t.on.kept = { text: 'Done. The Board shows it in about a minute.', repo: 'widgetshop' };
  await t.act('sel-hold')();
  assert.match(textOf(t.on.said.at(-1)), /Not done for #20: not done$/);
});

// Bug it catches: B.running was a single flag for the whole panel, so a batch sending in project A disabled the
// selection bar and made run() refuse selection actions in project B while A's batch was still in flight.
test('run and bar: a running batch in one project does not block selection actions in another project', async () => {
  const a = { repo: 'sample', repoUrl: 'https://github.com/example/sample', queue: [{ issue: 20 }, { issue: 21 }] };
  const b = { repo: 'widgetshop', repoUrl: 'https://github.com/example/widgetshop', queue: [{ issue: 5 }] };
  const t = board(a, []);
  t.press('sample:20');
  let finishA;
  t.on.wait = (what, ids, repo) => (repo === 'sample' ? new Promise((r) => { finishA = () => r(true); }) : null);
  const runA = t.act('sel-hold')();
  // Switch to project B while A's batch is still running.
  t.S.d = b; t.draw();
  t.press('widgetshop:5');
  assert.equal(t.btn('sel-hold').disabled, false, 'Hold in project B must stay enabled while project A runs a batch');
  const okB = await t.act('sel-hold')();
  assert.equal(okB, true, 'project B must run its batch while project A is still in flight');
  assert.deepEqual(JSON.parse(JSON.stringify(t.on.sent.filter(([, , r]) => r === 'widgetshop'))), [['hold', ['5'], 'widgetshop']]);
  // Switch back to project A while A's batch is still running: A stays blocked.
  t.S.d = a; t.draw();
  t.press('sample:21');
  assert.equal(t.btn('sel-hold').disabled, true, 'Hold in project A must stay disabled while A\'s batch runs');
  assert.equal(await t.act('sel-hold')(), false, 'project A must refuse a second batch while its first runs');
  assert.equal(t.on.said.at(-1), 'wait', 'refused batch reads wait text from DASH_APP.waitLine.text');
  finishA();
  await runA;
  assert.equal(t.btn('sel-hold').disabled, false, 'Hold in project A re-enables once its batch ends');
});

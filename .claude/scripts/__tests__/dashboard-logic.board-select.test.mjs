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

// Bug it catches (D3): Queue selection did not report per-item outcomes as replies arrived, flashed progress in
// .board-note, failed to decorate rows, lost skip reasons, or resent done/skipped rows on Retry across Start now,
// Queue, Hold, Depends on, and Close issue.
test('run with ACT_FEEDBACK tracks live outcomes, decorates rows, keeps skip reasons visible, and retries only failed items', async () => {
  const mkEl = (tag, cls, text) => {
    const kids = [], classes = new Set((cls || '').split(/\s+/).filter(Boolean)), listeners = {};
    const el = {
      tag, textContent: text ?? '', value: '', kids, dataset: {}, attrs: {}, style: {}, disabled: false,
      isConnected: true, hidden: false, parentElement: null,
      classList: {
        add: (...xs) => xs.forEach((x) => classes.add(x)),
        remove: (...xs) => xs.forEach((x) => classes.delete(x)),
        contains: (x) => classes.has(x),
        toggle: (x, on) => (on === undefined ? (classes.has(x) ? classes.delete(x) : classes.add(x)) : (on ? classes.add(x) : classes.delete(x))),
      },
      setAttribute(k, v) { this.attrs[k] = v; }, removeAttribute(k) { delete this.attrs[k]; },
      append(...xs) { for (const x of xs) { if (x && typeof x === 'object') x.parentElement = this; kids.push(x); } },
      prepend(...xs) { kids.unshift(...xs); }, replaceChildren(...xs) { kids.length = 0; this.append(...xs); },
      remove() { if (this.parentElement) { const i = this.parentElement.kids.indexOf(this); if (i >= 0) this.parentElement.kids.splice(i, 1); this.parentElement = null; } },
      after() {}, querySelector: (q) => (q === ':scope > .af-state' ? kids.find((k) => k && k.classList?.contains('af-state')) || null : null),
      querySelectorAll: () => [],
      addEventListener(t, fn) { (listeners[t] ||= []).push(fn); },
      emit(t) { for (const fn of listeners[t] || []) fn({ key: '', preventDefault() {} }); },
      closest: () => null,
    };
    Object.defineProperty(el, 'className', { get: () => [...classes].join(' '), set: (v) => { classes.clear(); String(v || '').split(/\s+/).filter(Boolean).forEach((x) => classes.add(x)); } });
    return el;
  };
  const win = { DASH_APP: { part: (n, fn) => { parts[n] = fn; }, chip: (t) => mkEl('span', 'chip', t), text: { fill: (el, t) => { el.append(t); return el; }, pathsIn: () => [] }, waitLine: { text: 'wait' } }, setTimeout: () => 1, clearTimeout() {}, queueMicrotask: (fn) => fn() };
  const parts = {};
  const ctx = { window: win, document: { documentElement: { dataset: {} }, addEventListener() {}, createElement: mkEl, querySelectorAll: () => [] } };
  win.DASH_APP.use = (n, c) => parts[n](c);
  vm.runInNewContext(read('act-feedback-rules.js'), ctx);
  vm.runInNewContext(read('act-feedback-dom.js'), ctx);
  vm.runInNewContext(read('act-feedback.js'), ctx);
  vm.runInNewContext(read('verify-ui.js'), ctx);
  vm.runInNewContext(read('board-followups.js'), ctx);
  vm.runInNewContext(read('board-select.js'), ctx);
  const d = { repo: 'sample', repoUrl: 'https://github.com/example/sample', queue: [{ issue: 1 }, { issue: 2 }, { issue: 3 }] };
  const sent = [], said = [], pending = [];
  const rowEls = new Map(['sample:1', 'sample:2', 'sample:3'].map((k) => {
    const r = mkEl('li', 'bcard'); r.dataset.sel = k; return [k, r];
  }));
  const S = { d, ctx: { h: mkEl, chip: (t) => mkEl('span', 'chip', t), setText() {}, renew() {}, tag: (r) => mkEl('span', 'tag', r) }, released: new Set() };
  const queueSend = (what, id, repo, opts) => {
    sent.push([what, id, repo, Boolean(opts?.quiet)]);
    return new Promise((resolve) => pending.push({ id, opts, resolve }));
  };
  const shared = {
    S, num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null), issues: list, ctl: () => ({ order: [] }),
    kinds: () => [], waitsOf: (x) => list(x.waitsFor), waitsOnly: () => false, PART: 'board', DEPENDS_MAX: 10,
    elOf: () => null, shape: (_, xs) => xs, unshaped: () => ({ held: [], queue: list(S.d.queue) }),
    followups: () => ({ soon: [], held: [] }), heldCardsOf: () => ({ all: [] }),
    startable: (x) => x.issue !== 2, movesOf: () => ({ mine: false }),
    button: (text, cls, k, title, fn) => Object.assign(mkEl('button', cls, text), { fn, dataset: { act: k } }),
    guarded: (k, tier, text, ask, act, label, fn) => Object.assign(mkEl('button', k, text), { fn, dataset: { act } }),
    rows: (box, xs) => { barNodes = xs; }, say: (x) => said.push(x),
    depNumbers: (t) => (String(t).match(/\d+/g) || []).map(Number),
    depend: (x, op, ns, repo, opts) => queueSend('depends', String(x.issue), repo, opts),
    send: (what, ids, cb, repo, undo, again, from, opts) => queueSend(what, ids[0], repo, opts),
  };
  shared.pinIds = parts['board-followups'](shared).pinIds;
  let barNodes = [], clickFn = null;
  const b = { addEventListener: (t, fn) => { if (t === 'click') clickFn = fn; }, before() {}, querySelectorAll: (q) => (q === '[data-sel]' ? [...rowEls.values()] : []) };
  const el = { querySelector: (q) => (q === '.board' ? b : null), querySelectorAll: () => [] };
  b.parentElement = el;
  shared.draw = () => sel.selDrawn(el);
  const sel = parts['board-select'](shared);
  const press = (k) => clickFn({ target: { closest: (q) => (q === '.sel-box' ? { closest: (p) => (p === '[data-sel]' ? { dataset: { sel: k } } : null) } : null) }, preventDefault() {}, stopPropagation() {} });
  const btnOf = (cls) => barNodes[0].kids.find((k) => k.className && k.className.split(' ').includes(cls));
  const flush = () => new Promise((r) => setImmediate(r));
  shared.draw();
  ['sample:1', 'sample:2', 'sample:3'].forEach(press);
  const nowRun = btnOf('sel-now').fn();
  await flush();
  // While #1 is in flight: live states, decorated rows, and no .board-note progress line.
  const mid = win.ACT_FEEDBACK.stateOf('board-sel:sample:now');
  assert.equal(mid.itemStates.get('sample:1').state, 'filing');
  assert.equal(mid.itemStates.get('sample:3').state, 'waiting');
  assert.equal(rowEls.get('sample:1').classList.contains('is-now'), true, 'in-flight row gets is-now');
  assert.equal(rowEls.get('sample:3').classList.contains('is-wait'), true, 'waiting row gets is-wait');
  assert.equal(said.length, 0, 'no interim .board-note progress while batch is running');
  assert.equal(sent[0][3], true, 'send called with quiet: true');
  // #1 succeeds -> #2 skips -> #3 enters flight.
  pending.shift().resolve(true);
  await flush(); await flush();
  assert.equal(mid.itemStates.get('sample:1').state, 'filed');
  assert.equal(mid.itemStates.get('sample:2').state, 'skipped');
  assert.equal(mid.itemStates.get('sample:3').state, 'filing');
  assert.equal(rowEls.get('sample:1').classList.contains('is-done'), true);
  assert.equal(rowEls.get('sample:2').classList.contains('is-wait'), true);
  assert.equal(rowEls.get('sample:3').classList.contains('is-now'), true);
  assert.equal(said.length, 0, 'still no interim .board-note progress between items');
  // #3 refuses via onRefuse.
  const p3 = pending.shift();
  p3.opts.onRefuse('blocked on lock');
  p3.resolve(false);
  await nowRun;
  const st = win.ACT_FEEDBACK.stateOf('board-sel:sample:now');
  assert.equal(st.phase, 'bad');
  assert.equal(st.itemStates.get('sample:1').state, 'filed');
  assert.equal(st.itemStates.get('sample:2').state, 'skipped');
  assert.match(st.itemStates.get('sample:2').reason, /not built itself/);
  assert.equal(st.itemStates.get('sample:3').state, 'not-filed');
  assert.match(st.itemStates.get('sample:3').reason, /blocked on lock/);
  assert.match(st.reason, /blocked on lock/, 'multi-item fail reason carries refusal detail for toasts');
  assert.match(st.summary, /1 started, 1 skipped, 1 not started/);
  assert.match(st.summary, /Skipped 1: not built itself \(#2\)/);
  assert.equal(rowEls.get('sample:3').classList.contains('is-bad'), true, 'failed row gets is-bad');
  assert.ok(rowEls.get('sample:3').querySelector(':scope > .af-state'), 'row renders .af-state slot');
  assert.equal(said.length, 1, 'final summary written once after completion');
  assert.deepEqual(Array.from(st.retryKeys), ['sample:3']);
  // Retry sends only #3.
  sent.length = 0;
  const retryRun = st.onRetry(st.retryKeys);
  await flush();
  assert.deepEqual(sent, [['now', '3', 'sample', true]]);
  const pr = pending.shift();
  pr.opts.onRefuse('still locked');
  pr.resolve(false);
  await retryRun;
  assert.equal(win.ACT_FEEDBACK.stateOf('board-sel:sample:now').phase, 'bad');
  // Changing selection after a failed action clears phase === 'bad' and restores the guarded button (E12).
  press('sample:1');
  assert.equal(win.ACT_FEEDBACK.stateOf('board-sel:sample:now'), null, 'selection change clears failed queue feedback');
  assert.equal(btnOf('sel-now').dataset.act, 'sel-now');
  assert.equal(btnOf('sel-now').fn !== undefined, true, 'guarded Start now handler restored after selection change');
  press('sample:1');
  // Verify Depends on via sel-depends -> input -> sel-dep-add.
  btnOf('sel-clear').fn();
  ['sample:1', 'sample:3'].forEach(press);
  btnOf('sel-depends').fn();
  const depBox = barNodes[0].kids.find((k) => k.className === 'sel-deps');
  const depInput = depBox.kids[0];
  const depAdd = depBox.kids[1];
  depInput.value = '9';
  depInput.emit('input');
  sent.length = 0;
  depAdd.fn();
  await flush();
  assert.equal(win.ACT_FEEDBACK.stateOf('board-sel:sample:depends').running, 'Updating');
  assert.deepEqual(sent[0], ['depends', '1', 'sample', true]);
  pending.shift().resolve(true);
  await flush(); await flush();
  const dp2 = pending.shift();
  dp2.opts.onRefuse('dep refused');
  dp2.resolve(false);
  await flush(); await flush();
  const depSt = win.ACT_FEEDBACK.stateOf('board-sel:sample:depends');
  assert.equal(depSt.phase, 'bad');
  assert.match(depSt.itemStates.get('sample:3').reason, /dep refused/);
  // Verify the remaining queue-selection actions wire their action-specific labels.
  for (const [cls, key, verb] of [
    ['sel-release', 'release', 'Queuing'],
    ['sel-hold', 'hold', 'Holding'],
    ['sel-close', 'close-issue', 'Closing'],
  ]) {
    if (barNodes.length) btnOf('sel-clear').fn();
    ['sample:1', 'sample:3'].forEach(press);
    const p = btnOf(cls).fn();
    await flush();
    assert.equal(win.ACT_FEEDBACK.stateOf(`board-sel:sample:${key}`).running, verb);
    while (pending.length) { pending.shift().resolve(true); await flush(); await flush(); }
    await p;
  }
});

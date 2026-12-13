// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, read, deliver, refresh, settle, full } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

test('/units keeps open details live and long rows reachable across project panel updates', () => {
  const w = new JSDOM(read('units.html'), { url: 'https://example.com/units', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = s => doc.querySelector(s);
    const snapshot = full(Date.now()), p = snapshot.panels;
    const machine = p.machine.data, board = p.board.data;
    p.health.data.limit = { usedPct: 44, timeLeftSec: 183600 };
    const f = machine.foremen[0];
    Object.assign(f, { waiter: { state: 'listening', pid: 123, running: true }, watchers: [{ name: 'belt', state: 'up' }],
      pluginBugs: 2, pluginNotes: [{ text: 'Check `one.js`' }, { text: 'Second note' }] });
    machine.projects.push({ repo: 'widgetshop', mode: 'pause', used: 1, cap: 4 });
    const card = p.belt.data.cards[0];
    card.live = { action: 'Read: first.js' };
    const landed = p.landed.data;
    landed.byRepo = { sample: { count: 9 } };
    landed.cards = Array.from({ length: 7 }, (_, i) => ({ ...landed.cards[0], card: 'c' + i, title: 'Landing ' + i }));
    let feed;
    w.EventSource = class extends w.EventTarget { constructor() { super(); feed = this; } };
    w.DASH = snapshot;
    for (const script of [...doc.scripts]) {
      const file = script.getAttribute('src').slice(1);
      if (file !== 'data.js') w.eval(read(file));
    }
    const update = id => feed.dispatchEvent(new w.MessageEvent('panel', { data: JSON.stringify({ id, part: p[id] }) }));
    const tab = name => $('button[data-tab="' + name + '"]').click();
    const main = () => $('main').textContent;
    assert.match(main(), /widgetshop/);
    assert.equal($('.strip button').textContent, '! 2 bugs');
    $('.strip button').click();
    assert.equal($('.bugs').hidden, false);
    assert.match($('.bugs').textContent, /one.jsSecond note/);
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'm' }));
    assert.equal($('#machine').hidden, false);
    assert.match($('#machine').textContent, /44% · 2 d 3 h/);
    // Clickable rows must not add action buttons to the mockup's Board controls.
    assert.deepEqual([...doc.querySelectorAll('main button')].map(b => b.textContent), ['! 2 bugs']);
    $('label.mx-row').click();
    assert.match($('.mx-detail').textContent, /Review.*first.js/);
    assert.equal($('label.mx-row').querySelectorAll('.st-bar').length, 6);
    assert.doesNotMatch(main(), /Landing 5/);
    $('.stack[role=link]').click();
    assert.equal($('.tab.active').dataset.tab, 'needs');
    assert.match($('#selected-need').textContent, /Staff see a new button/);
    tab('belt');
    assert.match(main(), /first.js/);
    tab('landed');
    assert.match(main(), /Landing 6.*\+2 more/);
    landed.cards[0].title = 'New arrival';
    update('landed');
    assert.match(main(), /New arrival/);
    tab('board');
    f.waiter.pid = 456;
    f.watchers[0].state = 'down';
    update('machine');
    assert.match($('#machine').textContent, /pid 456.*belt watcher · down/);
    const command = 'a'.repeat(500) + '.js';
    card.live.action = 'Read: ' + command;
    update('belt');
    assert.ok($('.mx-detail').textContent.includes(command));
    assert.ok([...doc.querySelectorAll('.row')].some(r => r.textContent.includes(command)));
    board.queue[0].title = 'New pick';
    update('board');
    p.lanes.data.records[0].fast.ahead = 17;
    update('lanes');
    assert.match(main(), /New pick.*New arrival.*17 ahead/);
    assert.equal($('.bugs').hidden, false);
    card.track.at = 3;
    card.track.tests = { done: 72, of: 89, failed: 2 };
    update('belt');
    assert.equal($('.mx-detail progress').value, 72);
    assert.equal($('.row progress').max, 89);
    // A finished file must not fill the bar for the whole run on any surface.
    card.track.tests = { done: 25, of: 25 };
    card.track.files = { run: 3, of: 40, now: { file: 'a.test.sh' } };
    update('belt');
    const checkRun = selector => {
      const bar = $(selector);
      assert.equal(bar.value, 3);
      assert.equal(bar.max, 40);
      assert.equal(bar.getAttribute('aria-label'), 'file 4 of 40');
    };
    checkRun('.mx-detail progress');
    checkRun('.row progress');
    tab('belt');
    checkRun('.stack progress');
    // jsdom has no layout. Check the scroll and wrap rules that keep long commands reachable.
    const style = doc.createElement('style');
    style.textContent = read('units.css');
    doc.head.append(style);
    assert.equal(w.getComputedStyle($('main')).overflowY, 'auto');
    assert.equal(w.getComputedStyle($('main')).overflowWrap, 'anywhere');
  } finally {
    w.close();
  }
});

test('/units?project=sample shows the shared Foreman and its workers on the Board tab', () => {
  const w = new JSDOM(read('units.html'), { url: 'https://example.com/units?project=sample', runScripts: 'outside-only' }).window;
  try {
    const snapshot = full();
    snapshot.panels.machine.data.foremen = [
      { projects: ['other'], held: false },
      { projects: ['group', 'sample'], held: true, waiter: { state: 'listening' },
        watchers: [{ name: 'conveyor', state: 'up' }, { name: 'limit', state: 'down' }] },
    ];
    // Freeze the page scripts before units.js appends its data.js fallback.
    for (const script of [...w.document.scripts]) {
      const file = script.getAttribute('src').slice(1);
      if (file === 'data.js') w.DASH = snapshot;
      else w.eval(read(file));
    }
    const foremen = w.document.querySelector('.foremen').textContent;
    assert.match(foremen, /Foreman of group, sample/);
    assert.doesNotMatch(foremen, /other/);
    const fields = w.document.querySelector('.foremen').children;
    assert.equal(fields[2].textContent, 'Waiter', 'the grid label must not end with a separator');
    assert.equal(fields[3].textContent, 'listening');
    assert.match(foremen, /conveyor watcher · up/);
    assert.match(foremen, /limit watcher · down/);
  } finally {
    w.close();
  }
});

test('/units keeps clicks, hotkeys and live updates on the selected project through a feed outage', async () => {
  const w = new JSDOM(read('units.html'), { url: 'https://dash.test/units?project=two', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = (selector) => doc.querySelector(selector);
    const key = 'conveyor-board-layout-2';
    w.localStorage.setItem(key, JSON.stringify({ density: 'compact' }));
    w.matchMedia = () => ({ matches: false });
    const posts = [];
    w.fetch = async (url, options) => {
      assert.equal(url, '/control');
      assert.equal(options.method, 'POST');
      posts.push(JSON.parse(options.body));
      return { ok: true };
    };
    let feed;
    w.EventSource = class extends w.EventTarget {
      constructor(url) { super(); this.url = url; feed = this; }
    };
    const emit = (type, data) => feed.dispatchEvent(new w.MessageEvent(type, { data: JSON.stringify(data) }));
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    let now = 0;
    w.Date.now = () => now;
    const picked = [];
    w.HTMLElement.prototype.scrollIntoView = function () { picked.push(this.id); };
    for (const script of doc.scripts) {
      const file = script.getAttribute('src').slice(1);
      if (file !== 'data.js') w.eval(read(file));
    }
    assert.equal(feed.url, '/events?repo=two');
    const snapshot = full(), { board, machine, metrics } = snapshot.panels;
    const cards = (n) => Array.from({ length: n }, (_, issue) => ({ issue: issue + 1, title: 'Second project' }));
    const repo = 'two';
    const record = { repo, control: { mode: 'run' }, todayUsd: 142.8, queue: cards(3), waits: cards(2), landed: cards(14), unpushed: cards(2) };
    record.queue[0].title = 'Fix `units.html` link';
    board.data.others = { two: record };
    machine.data.projects.push({ repo, belt: cards(4), needs: cards(2) });
    machine.data.foremen = [{ projects: [repo], held: true, waiter: { state: 'listening' } }];
    metrics.data.records.push({ repo, rates: { h24: { cardsPerHour: 1.42, usdPerHour: 6.18 } } });
    emit('snapshot', snapshot);
    assert.equal($('.foremen').children[3].textContent, 'listening');
    assert.equal($('.top-metric').textContent, '1.42/h · $6.18/h');
    assert.equal($('.top-spend').textContent, '$142.80');
    const click = (label, target) => {
      const button = [...doc.querySelectorAll('button, a')].find((b) => b.textContent === label);
      assert.ok(button, label);
      button.click();
      if (target) assert.equal($('.active').dataset.tab, target);
    };
    assert.equal(doc.documentElement.dataset.theme, 'light', 'an unset theme must follow a light system');
    click('◐');
    assert.equal(doc.documentElement.dataset.theme, 'dark');
    assert.deepEqual(JSON.parse(w.localStorage.getItem(key)), { theme: 'dark', density: 'compact' });
    $('a').onclick = (e) => e.preventDefault();
    click('↗');
    assert.equal($('a').getAttribute('href'), 'index.html');
    click('Belt 4', 'belt');
    $('main').scrollTop = 47;
    click('Ready 3', 'board');
    // A redraw used to print literal backticks instead of a code span.
    assert.equal($('#pick + .row').textContent, '1.#1Fix units.html link');
    assert.equal($('#pick + .row code').textContent, 'units.html');
    click('Wait 2', 'board');
    assert.deepEqual(picked, ['pick', 'pick']);
    click('Needs 2', 'needs');
    click('Board', 'board');
    click('Actions', 'actions');
    click('Landed 14', 'landed');
    const press = (key) => doc.dispatchEvent(new w.KeyboardEvent('keydown', { key }));
    ['board', 'actions', 'belt', 'needs', 'landed'].forEach((name, i) => {
      press(String(i + 1));
      assert.equal($('.active').dataset.tab, name);
      if (name === 'belt') assert.equal($('main').scrollTop, 47);
    });
    click('▸ Machine');
    assert.equal($('#machine').hidden, false);
    press('m');
    assert.equal($('#machine').hidden, true);
    click('⏸ Pause');
    await settle();
    click('Undo');
    await settle();
    click('↑ Push (2)');
    now += 5000;
    click('Confirm push');
    assert.equal(posts.length, 2, 'late confirmation must only rearm');
    now += 4999;
    click('Confirm push');
    await settle();
    assert.deepEqual(posts, ['pause', 'resume', 'push-now'].map((action) => ({ repo, action, args: [] })));
    const spend = () => $('.top-spend').textContent;
    feed.onerror();
    record.todayUsd = 143;
    machine.data.foremen[0].waiter.state = 'waiting';
    deliver(w, snapshot);
    assert.equal(spend(), '$143.00');
    click('Board', 'board');
    assert.equal($('.foremen').children[3].textContent, 'waiting');
    refresh(w);
    record.todayUsd = 144;
    deliver(w, snapshot);
    assert.equal(spend(), '$144.00');
    refresh(w);
    emit('snapshot', { panels: { board: { data: { ...record, todayUsd: 145 } } } });
    deliver(w, snapshot);
    assert.equal(spend(), '$145.00', 'late data.js must not overwrite SSE');
    emit('panel', { id: 'board', part: { data: { ...record, todayUsd: 146, control: { mode: 'pause' } } } });
    assert.equal(spend(), '$146.00');
    assert.equal($('#pause').textContent, '▶ Resume');
    // Losing the selected project must not detach Machine or leave stale waiter data.
    emit('snapshot', { panels: { board: { data: { repo: 'sample' } } } });
    press('m');
    assert.equal($('main #machine').hidden, false);
    assert.equal($('#machine').textContent, 'No machine data');
  } finally {
    w.close();
  }
});

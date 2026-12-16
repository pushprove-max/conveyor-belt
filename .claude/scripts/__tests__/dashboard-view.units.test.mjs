// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, read, deliver, refresh, settle, full, next } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

for (const pulse of [false, true]) {
  test(`${pulse ? '/pulse' : 'Board'} refresh replaces stale Foreman delivery and copies the selected wake`, () => {
    const w = pulse ? new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse', runScripts: 'outside-only' }).window : v2();
    try {
      if (pulse) {
        w.intervals = [];
        w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
        for (const script of [...w.document.scripts]) {
          const file = script.getAttribute('src').slice(1);
          if (file !== 'data.js') w.eval(read(file));
        }
        // jsdom has no layout. Load the stylesheets pulse.html links to catch #3618 (ct-base.css bullets and 36px .btn leaking into .strip).
        const style = w.document.createElement('style');
        style.textContent = [...w.document.querySelectorAll('link[rel=stylesheet]')]
          .map(link => read(link.getAttribute('href').slice(1))).join('\n');
        w.document.head.append(style);
      } else shown(w, 'machine');
      const copied = [];
      Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: async s => copied.push(s) } });
      const data = full(), summaries = ['first', 'blocked `card`'];
      function check(monitoring, delivery, pendingSummary, label, send = next) {
        data.panels.machine.data.foremen[0].delivery = { monitoring, delivery, pendingSummary, pendingCount: pendingSummary.length };
        send(w, data);
        const row = w.document.querySelector(pulse ? '.strip' : '.foreman.row');
        assert.ok(row.textContent.includes(label), row.textContent);
        const actions = [...row.querySelectorAll('.output-copy')];
        if (!pendingSummary.length) return assert.equal(actions.length, 0);
        assert.ok(row.textContent.includes('blocked card'));
        assert.deepEqual(actions.map(b => b.textContent), ['Copy wake', 'Copy wake', 'Copy terminal command']);
        if (pulse) {
          const list = row.querySelector('.foreman-waiting');
          assert.equal(list.parentElement, row, 'wake list sits on its own row in .strip, not inside .inline');
          const listStyle = w.getComputedStyle(list);
          assert.equal(listStyle.listStyleType, 'none');
          assert.equal(listStyle.flexBasis, '100%');
          assert.equal(listStyle.marginLeft, '0px');
          for (const item of list.querySelectorAll('li')) {
            assert.equal(w.getComputedStyle(item).display, 'flex');
            assert.equal(w.getComputedStyle(item).listStyleType, 'none');
          }
          assert.equal(w.getComputedStyle(actions[0].parentElement).marginTop, '0px');
          const btnStyle = w.getComputedStyle(actions[0]);
          assert.equal(btnStyle.minHeight, '0px');
          assert.equal(btnStyle.marginTop, '0px');
          assert.equal(btnStyle.whiteSpace, 'nowrap');
        }
        actions[1].click();
        actions[2].click();
        assert.deepEqual(copied.splice(0), [summaries[1], 'conveyor.sh foreman --cli antigravity']);
      }
      check('running', 'armed', [], 'Watching', deliver);
      check('running', 'missing', [], 'Watching · Chat disconnected');
      check('running', 'missing', summaries, '2 wakes waiting');
      check('expired', 'missing', summaries, 'Monitoring stopped · 2 wakes saved');
      if (pulse) {
        // Waiting wakes append after bugNotes so the bug button stays on the top row before the wake copy buttons.
        Object.assign(data.panels.machine.data.foremen[0], {
          pluginBugs: 1,
          delivery: { monitoring: 'running', delivery: 'missing', pendingSummary: [summaries[0]], pendingCount: 1 },
        });
        next(w, data);
        const strip = w.document.querySelector('.strip');
        assert.equal(strip.querySelector('button').textContent, '! 1 bug');
        assert.deepEqual([...strip.querySelectorAll('.output-copy')].map(b => b.textContent), ['Copy wake', 'Copy terminal command']);
        delete data.panels.machine.data.foremen[0].pluginBugs;
      }
      check('running', 'armed', [], 'Watching');
    } finally {
      w.close();
    }
  });
}

test('/pulse guards the current target and count, and reopens evidence without stale lines or shots', async () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse/', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = s => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    const { belt, board, machine, needs } = data.panels;
    const [yes] = needs.data.cards.waiting, [blocked] = needs.data.cards.blocked;
    blocked.track = { records: [{ name: 'review 1 (NO-GO)', at: 't1' }, { name: 'review 2 (NO-GO)', at: 't2' }] };
    const posts = [], reads = [];
    let now = 0, feed, copied;
    w.Date.now = () => now;
    w.navigator.clipboard = { writeText(path) { copied = path; } };
    w.EventSource = class extends w.EventTarget { constructor() { super(); feed = this; } };
    w.fetch = async (url, options) => {
      if (options) {
        posts.push([url, JSON.parse(options.body)]);
        return { ok: true };
      }
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      reads.push(url);
      const msg = 'line ' + reads.length + ' <script>';
      if (url.startsWith('/donewhen?')) return { ok: true, json: () => ({ items: [{ builder: 'See src/extra.js' }] }) };
      const excerpts = [...yes.files.paths.slice(0, 2), blocked.tail].map(at => ({ at, from: 10, lines: [msg] }));
      // The same place in two rounds must show only the citing review, even with a ./ prefix.
      const at = blocked.reason.split(' ').pop();
      excerpts.push({ review: 't2', at: './' + at, from: 10, lines: [msg] },
        { review: 't1', at, from: 10, lines: ['obsolete'] });
      return { ok: true, json: () => url.startsWith('/debug?') ? { debuggers: [{ text: msg }] } : { excerpts } };
    };
    w.DASH = data;
    for (const script of [...doc.scripts]) {
      const file = script.getAttribute('src').slice(1);
      if (file !== 'data.js') w.eval(read(file));
    }
    await settle();
    assert.equal(doc.querySelector('a').href, 'https://example.com/index.html', '/pulse/ must link back to the Board root');
    const update = () => feed.dispatchEvent(new w.MessageEvent('snapshot', { data: JSON.stringify(data) }));
    const press = key => doc.dispatchEvent(new w.KeyboardEvent('keydown', { key }));
    const click = name => {
      const el = [...doc.querySelectorAll('main button, main a, dialog button')].find(b => b.textContent === name);
      assert.ok(el, name);
      el.click();
    };
    const check = async (action, args = [], repo = 'sample') => {
      assert.match($('#notice').textContent, /Sending/);
      await settle();
      assert.deepEqual(posts.splice(0), [repo ? ['/control', { action, args, repo }] : ['/machine', { action }]]);
      assert.match($('#notice').textContent, /accepted/);
    };
    const twice = async (name, key, ...request) => {
      click(name);
      assert.equal(posts.length, 0, name);
      assert.match($('#notice').textContent, /again/);
      if (key) press(key);
      else click(name);
      await check(...request);
    };
    $('.tab[data-tab=actions]').click();
    click('Pause after current p');
    await check('pause');
    press('u');
    await check('resume');
    press('p');
    await check('pause');
    click('Stop now: requeue 4 s');
    now += 5000;
    press('s');
    assert.equal(posts.length, 0);
    belt.data.cards.shift();
    update();
    await twice('Stop now: requeue 3 s', 's', 'stop');
    click('Resume');
    await check('resume', [], 'widgetshop');
    assert.ok($('#notice button'), 'Resume from pause can be undone');
    // Undo would pause a stopped project instead of restoring Stop, from either Resume button.
    board.data.control.mode = 'stop';
    update();
    for (const resume of [() => click('Resume p'), () => $('#pause').click()]) {
      resume();
      await check('resume');
      assert.equal($('#notice button'), null);
      press('u');
      assert.equal(posts.length, 0);
    }
    board.data.control.mode = 'run';
    update();
    await twice('Stop now: requeue 0', null, 'stop', [], 'widgetshop');
    click('Pause all projects a');
    await check('pause', [], null);
    press('u');
    await check('resume', [], null);
    await twice('Push landed l', 'l', 'full-test', ['push']);
    await twice('Push now n', 'n', 'push-now');
    await twice('Run full test suite t', 't', 'full-test');
    const link = $('main a');
    link.onclick = e => e.preventDefault();
    click('Edit on Board ↗');
    assert.equal(link.href, 'https://example.com/index.html?notesOf=sample&notes=1.32.0#release-notes');
    const cards = async keys => {
      for (const [name, key, action, target] of [['Approve', 'a', 'approve', '3359'], ['Decline', 'd', 'decline', '3359'],
        ['Retry', 'r', 'retry', '3354'], ['Fix', 'f', 'retry', '3354'], ['Hold', 'h', 'unblock', '3354'], ['Close', 'c', 'close', '3354']]) {
        if (keys) $('[data-need-card$="' + target + '"]').focus();
        const caption = keys ? name + ' ' + key : name;
        if (name === 'Hold') {
          click(caption);
          await check(action, [target]);
          press('u');
          await check('release', [target]);
          if (keys) { press('h'); await check(action, [target]); }
        } else await twice(caption, keys && key, action, name === 'Fix' ? [target, '--fresh'] : [target]);
      }
    };
    await cards(false);
    machine.data.state = 'paused';
    board.data.fullTest.last = { state: 'passed', ended: new Date(now - 4800000).toISOString() };
    board.data.landingPr = { number: 12 };
    board.data.releaseRun = { version: '1.32.0', state: 'failed' };
    update();
    assert.match($('main').textContent, /passed 1 h 20 min ago/);
    press('a');
    await check('resume', [], null);
    await twice('Merge the pull request g', 'g', 'merge-pr', ['12']);
    // A new landing PR must not inherit the previous dock confirmation or replace Push.
    const merge = $('#dock [data-act="merge-pr"]');
    merge.click();
    board.data.landingPr = { number: 3415 };
    update();
    assert.equal(merge.hidden, false);
    assert.equal(merge.textContent, 'Merge PR #3415');
    const push = merge.previousElementSibling;
    assert.equal(push.hidden, false);
    assert.match(push.textContent, /^↑ Push/);
    merge.click();
    assert.equal(posts.length, 0);
    assert.equal(merge.textContent, 'Confirm merge');
    merge.click();
    await check('merge-pr', ['3415']);
    assert.equal($('#notice').textContent, 'sample · merge-pr accepted');
    board.data.landingPr = null;
    update();
    assert.equal(merge.hidden, true);
    assert.equal(merge.disabled, true);
    await twice('Release without tests', null, 'release-run', ['skip', '1.32.0']);
    $('.tab[data-tab=needs]').click();
    $('.need-head').click();
    assert.equal($('.shots'), null);
    $('.need-head').click();
    await cards(true);
    for (const tag of ['changed: ct-shell.css:184', 'changed: ct-top.js:42', 'test: dashboard_stream.test.py:212',
      'log: c4-3354.test', 'finding: dashboard_stream.py:318', 'log: c4-3354.test', 'changed: ct-shell.css:184']) {
      click(tag);
      await settle();
      const log = tag.startsWith('log');
      assert.equal(reads.at(-1), log ? '/debug?repo=sample&round=run-1' :
        '/excerpts?repo=sample&card=' + (tag.startsWith('changed') ? yes.card : blocked.card));
      assert.ok($('.drawer-body').textContent.includes('line ' + reads.length + ' <script>'));
      assert.doesNotMatch($('.drawer-body').textContent, /obsolete/);
      assert.equal($('dialog script'), null);
      if (tag.endsWith('184')) {
        click('Copy Path');
        assert.equal(copied, '.claude/dashboard/ct-shell.css');
        assert.equal($('dialog a').href, 'https://github.com/example/sample/blob/HEAD/.claude/dashboard/ct-shell.css#L184');
      }
      if (log) press('Escape');
      else click('Close');
      assert.equal($('dialog'), null);
    }
    for (const [i, caption] of ['Before', 'After'].entries()) {
      const shot = doc.querySelectorAll('.shot')[i];
      assert.ok(shot.textContent.startsWith(caption));
      const url = '/shot?repo=sample&card=c4-3359&file=' + (i ? 'a' : 'b').repeat(40) + '.png';
      assert.equal(shot.querySelector('img').getAttribute('src'), url);
      shot.click();
      assert.equal($('dialog img').getAttribute('src'), url);
      if (i) press('Escape');
      else click('Close');
      assert.equal($('dialog'), null);
    }
    yes.files.paths.push('src/extra.js');
    update();
    click('changed: extra.js');
    await settle();
    assert.equal(reads.at(-1), '/donewhen?repo=sample&card=c4-3359');
    assert.match($('.drawer-body').textContent, /See src\/extra.js/);
    click('Close');
    yes.patch = 'new';
    Object.assign(blocked, { issue: 0, name: 'Split part of #3354', waitsOn: null });
    update();
    assert.equal($('.shots'), null);
    await twice('Retry fresh', null, 'retry', [blocked.card, '--fresh']);
  } finally { w.close(); }
});

test('/pulse keeps open details live and long rows reachable across project panel updates', () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse', runScripts: 'outside-only' }).window;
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
    Object.assign(card, { issue: 0, name: 'Split part of #3409', part: { n: 2, of: 4 } });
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
    // The Build Matrix must drop a stale split position when the next snapshot omits it.
    assert.equal($('.mx-row .ident').textContent, 'Split part of #3409 (2 of 4)');
    delete card.part;
    update('belt');
    assert.equal($('.mx-row .ident').textContent, 'Split part of #3409');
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

test('/pulse?project=sample shows the shared Foreman and its workers on the Board tab', () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse?project=sample', runScripts: 'outside-only' }).window;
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

test('/pulse keeps clicks, hotkeys and live updates on the selected project through a feed outage', async () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://dash.test/pulse?project=two', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = (selector) => doc.querySelector(selector);
    const key = 'conveyor-board-layout-2';
    w.localStorage.setItem(key, JSON.stringify({ density: 'compact' }));
    w.matchMedia = () => ({ matches: false });
    const posts = [];
    w.fetch = async (url, options) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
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
    await settle(); // Read actions.json before the first dock click.
    const snapshot = full(), { board, machine, metrics } = snapshot.panels;
    const cards = (n) => Array.from({ length: n }, (_, issue) => ({ issue: issue + 1, title: 'Second project' }));
    const repo = 'two';
    const record = { repo, control: { mode: 'run' }, todayUsd: 142.8, queue: cards(3), waits: cards(2), landed: cards(14), unpushed: cards(2) };
    record.queue[0].title = 'Fix `pulse.html` link';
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
    assert.equal($('#pick + .row').textContent, '1.#1Fix pulse.html link');
    assert.equal($('#pick + .row code').textContent, 'pulse.html');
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

// Bug it catches (#3550): scoped SSE snapshot and panel events send empty board.others and tests.others, so /pulse
// opened with no ?project= lost every non-steered project's queue, pick, push and test map unless it hydrates and
// refreshes them via GET /part using partRevs and revsRun.
test('/pulse without ?project= hydrates all projects via GET /part and preserves or refreshes them across scoped SSE events', async () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const fetches = [];
    let widgetQueueTitle = 'Widget v1 pick', widgetSources = 11;
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      fetches.push(url);
      if (url === '/part?repo=widgetshop&tab=overview') {
        return { ok: true, json: async () => ({ panels: { board: { error: null, data: {
          repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {},
          control: { mode: 'run' }, queue: [{ issue: 42, title: widgetQueueTitle }], waits: [], landed: [], unpushed: [],
        } } } }) };
      }
      if (url === '/part?repo=widgetshop&tab=tests') {
        return { ok: true, json: async () => ({ panels: { tests: { error: null, data: {
          repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {},
          testMap: { state: 'made', sources: widgetSources, tests: 7, age: 0 },
        } } } }) };
      }
      throw new Error(`unexpected fetch ${url}`);
    };
    let feed;
    w.EventSource = class extends w.EventTarget {
      constructor(url) { super(); this.url = url; feed = this; }
    };
    const emit = (type, data) => feed.dispatchEvent(new w.MessageEvent(type, { data: JSON.stringify(data) }));
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) {
      const file = script.getAttribute('src').slice(1);
      if (file !== 'data.js') w.eval(read(file));
    }
    assert.equal(feed.url, '/events');

    const scoped = (run, bRev, sRev, wRev, sTitle) => {
      const s = full();
      s.panels.board.data = { ...s.panels.board.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {},
        queue: [{ issue: 1, title: sTitle }] };
      s.panels.tests.data = { ...s.panels.tests.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {},
        testMap: { state: 'made', sources: 5, tests: 3, age: 0 } };
      s.panels.machine.data.projects = [
        { repo: 'sample', mode: 'run', used: 0, cap: 2 },
        { repo: 'widgetshop', mode: 'run', used: 0, cap: 2 },
      ];
      return {
        ...s,
        revsRun: run,
        revs: { ...Object.fromEntries(Object.keys(s.panels).map((k) => [k, 1])), board: bRev },
        partRevs: { board: { sample: sRev, widgetshop: wRev }, tests: { sample: 1, widgetshop: 1 } },
      };
    };

    // Initial scoped snapshot hydrates widgetshop board and tests via GET /part.
    emit('snapshot', scoped('run-a', 1, 1, 1, 'Sample v1 pick'));
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=overview', '/part?repo=widgetshop&tab=tests']);
    assert.match($('main').textContent, /Sample v1 pick/);
    assert.match($('main').textContent, /Widget v1 pick/);
    assert.match($('#machine').textContent, /11 src · 7 tests/);

    // Sample-only incremental board panel event (widgetshop partRev stays 1) preserves widgetshop with zero fetch.
    const s2 = scoped('run-a', 2, 2, 1, 'Sample v2 pick');
    emit('panel', { id: 'board', rev: 2, partRevs: { sample: 2, widgetshop: 1 }, part: s2.panels.board, updatedAt: s2.updatedAt });
    await settle();
    assert.deepEqual(fetches, [], 'sample-only board update must not re-fetch widgetshop');
    assert.match($('main').textContent, /Sample v2 pick/);
    assert.match($('main').textContent, /Widget v1 pick/);

    // Widgetshop partRev bump (1 -> 2) refreshes widgetshop board via GET /part without dropping it mid-flight.
    widgetQueueTitle = 'Widget v2 pick';
    const s3 = scoped('run-a', 3, 2, 2, 'Sample v2 pick');
    emit('panel', { id: 'board', rev: 3, partRevs: { sample: 2, widgetshop: 2 }, part: s3.panels.board, updatedAt: s3.updatedAt });
    assert.match($('main').textContent, /Widget v1 pick/, 'keeps widgetshop visible while refreshing');
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0), ['/part?repo=widgetshop&tab=overview']);
    assert.match($('main').textContent, /Widget v2 pick/);

    // Server restart (new revsRun 'run-b', revs reset to 1) invalidates cached widgetshop parts and re-fetches both.
    widgetQueueTitle = 'Widget run-b pick';
    widgetSources = 19;
    emit('snapshot', scoped('run-b', 1, 1, 1, 'Sample run-b pick'));
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=overview', '/part?repo=widgetshop&tab=tests']);
    assert.match($('main').textContent, /Widget run-b pick/);
    assert.match($('#machine').textContent, /19 src · 7 tests/);
  } finally {
    w.close();
  }
});

// Bug it catches (units.js:149): /pulse without ?project= turned non-OK GET /part replies into null and dropped
// rejected fetches with no fault mark, then re-sent the failing request on every later snapshot or panel event.
test('/pulse without ?project= surfaces failed GET /part faults without re-sending on later events and clears on recovery', async () => {
  const w = new JSDOM(read('pulse.html'), { url: 'https://example.com/pulse', runScripts: 'outside-only' }).window;
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const fetches = [];
    let boardMode = 'ok', testsMode = 'missing';
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      fetches.push(url);
      if (url === '/part?repo=widgetshop&tab=overview') {
        if (boardMode === 'reject') throw new Error('connection reset');
        return { ok: true, json: async () => ({ panels: { board: { error: null, data: {
          repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {},
          control: { mode: 'run' }, queue: [{ issue: 42, title: `Widget ${boardMode} pick` }], waits: [], landed: [], unpushed: [],
        } } } }) };
      }
      if (url === '/part?repo=widgetshop&tab=tests') {
        if (testsMode === 'missing') {
          return { ok: false, status: 404, text: async () => 'the Board holds no project widgetshop' };
        }
        return { ok: true, json: async () => ({ panels: { tests: { error: null, data: {
          repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {},
          testMap: { state: 'made', sources: 13, tests: 9, age: 0 },
        } } } }) };
      }
      throw new Error(`unexpected fetch ${url}`);
    };
    let feed;
    w.EventSource = class extends w.EventTarget {
      constructor(url) { super(); this.url = url; feed = this; }
    };
    const emit = (type, data) => feed.dispatchEvent(new w.MessageEvent(type, { data: JSON.stringify(data) }));
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) {
      const file = script.getAttribute('src').slice(1);
      if (file !== 'data.js') w.eval(read(file));
    }

    const scoped = (run, bRev, sRev, wRev, tRev, tScopes) => {
      const s = full();
      s.panels.board.data = { ...s.panels.board.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {},
        queue: [{ issue: 1, title: 'Sample pick' }] };
      s.panels.tests.data = { ...s.panels.tests.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {},
        testMap: { state: 'made', sources: 5, tests: 3, age: 0 } };
      s.panels.machine.data.projects = [
        { repo: 'sample', mode: 'run', used: 0, cap: 2 },
        { repo: 'widgetshop', mode: 'run', used: 0, cap: 2 },
      ];
      return {
        ...s,
        revsRun: run,
        revs: { ...Object.fromEntries(Object.keys(s.panels).map((k) => [k, 1])), board: bRev, tests: tRev },
        partRevs: { board: { sample: sRev, widgetshop: wRev }, tests: tScopes },
      };
    };

    // Proof input: host whose tests part does not hold widgetshop (part_of returns None -> 404).
    emit('snapshot', scoped('run-a', 1, 1, 1, 1, { sample: 1 }));
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=overview', '/part?repo=widgetshop&tab=tests']);
    const faults = () => [...doc.querySelectorAll('.part-fault')].map((el) => el.textContent);
    assert.equal(faults().length, 1, 'failed tests GET /part must show a fault mark');
    assert.match(faults()[0], /Fault/);
    assert.match(faults()[0], /widgetshop.*Tests/);
    assert.match(faults()[0], /the Board holds no project widgetshop/);
    assert.match($('#machine').textContent, /widgetshop.*the Board holds no project widgetshop/);

    // Later unrelated panel event, sample-only tests panel event, and same-run snapshot must not re-send the failing fetch.
    const s2 = scoped('run-a', 2, 2, 1, 1, { sample: 1 });
    emit('panel', { id: 'board', rev: 2, partRevs: { sample: 2, widgetshop: 1 }, part: s2.panels.board, updatedAt: s2.updatedAt });
    const s3 = scoped('run-a', 2, 2, 1, 2, { sample: 2 });
    emit('panel', { id: 'tests', rev: 2, partRevs: { sample: 2 }, part: s3.panels.tests, updatedAt: s3.updatedAt });
    emit('snapshot', s3);
    await settle(); await settle();
    assert.deepEqual(fetches, [], 'later panel and snapshot events with unchanged scope must not re-send failed GET /part');
    assert.equal(faults().length, 1, 'fault mark stays visible after later events');

    // A rejected fetch on a changed board scope also surfaces a fault mark without re-sending on later events.
    boardMode = 'reject';
    const s4 = scoped('run-a', 3, 2, 2, 2, { sample: 2 });
    emit('panel', { id: 'board', rev: 3, partRevs: { sample: 2, widgetshop: 2 }, part: s4.panels.board, updatedAt: s4.updatedAt });
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0), ['/part?repo=widgetshop&tab=overview']);
    assert.equal(faults().length, 2, 'both failed board and failed tests parts must show fault marks');
    assert.ok(faults().some((t) => /widgetshop.*Board/.test(t) && /connection reset/.test(t)));
    emit('panel', { id: 'belt', rev: 2, part: s4.panels.belt, updatedAt: s4.updatedAt });
    await settle();
    assert.deepEqual(fetches, [], 'unrelated panel event must not re-send rejected GET /part');

    // Fault mark stays visible on other Pulse tabs too.
    $('.tab[data-tab="belt"]').click();
    assert.equal(faults().length, 2);
    $('.tab[data-tab="board"]').click();

    // Recovery: when widgetshop appears in tests partRevs, tests retries and clears its fault while board fault remains.
    testsMode = 'ok';
    const s5 = scoped('run-a', 3, 2, 2, 3, { sample: 2, widgetshop: 1 });
    emit('panel', { id: 'tests', rev: 3, partRevs: { sample: 2, widgetshop: 1 }, part: s5.panels.tests, updatedAt: s5.updatedAt });
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0), ['/part?repo=widgetshop&tab=tests']);
    assert.equal(faults().length, 1, 'tests fault clears on recovery while board fault remains');
    assert.match($('#machine').textContent, /13 src · 9 tests/);

    // Server restart (new revsRun) retries board and clears the remaining fault.
    boardMode = 'recovered';
    emit('snapshot', scoped('run-b', 1, 1, 1, 1, { sample: 1, widgetshop: 1 }));
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=overview', '/part?repo=widgetshop&tab=tests']);
    assert.equal(faults().length, 0, 'all fault marks clear once all parts succeed');
    assert.match($('main').textContent, /Widget recovered pick/);
  } finally {
    w.close();
  }
});

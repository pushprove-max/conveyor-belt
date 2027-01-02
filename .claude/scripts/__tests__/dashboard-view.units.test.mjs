// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { STORE, mockFeed, cases, read, deliver, refresh, settle, full, next, pageVisibility, seen, pending } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
function pulseDom(url) {
  const w = new JSDOM(read('pulse.html'), { url, runScripts: 'outside-only' }).window;
  w.WebSocket = undefined;
  pageVisibility(w);
  return w;
}
function mediaRule(sheet, query, selector) {
  for (const rule of sheet.cssRules) {
    if (rule.type !== 4 || rule.conditionText !== query) continue;
    for (const inner of rule.cssRules) {
      if (inner.selectorText?.split(',').some((s) => s.trim() === selector)) return inner.style;
    }
  }
  return null;
}

function startPulse(w) {
  w.intervals = [];
  w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
  for (const script of [...w.document.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
}

function singleProjectActions() {
  const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
  delete data.panels.board.data.others;
  return data;
}

// Bug it catches (#4414): a trailing project name looked like the owner of the next Foreman's fault.
test('/pulse groups each Foreman fault with its project and keeps a single Foreman unlabelled', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    startPulse(w);
    const data = full();
    const foremen = data.panels.machine.data.foremen;
    foremen[0].waiter = { state: 'listening' };
    foremen.push({ projects: ['other'], held: true, waiter: { state: 'down: connection lost' } });
    deliver(w, data);
    const labels = el => Array.from(el.children, child => child.textContent);
    const groups = w.document.querySelectorAll('.strip .foreman');
    assert.deepEqual(Array.from(groups, labels), [
      ['sample', 'Foreman listening'],
      ['other', 'Foreman not listening', 'down: connection lost'],
    ]);
    foremen.shift();
    next(w, data);
    const single = labels(w.document.querySelector('.strip .grow'));
    assert.deepEqual(single.slice(0, 2), ['Foreman not listening', 'down: connection lost']);
    assert.ok(!single.includes('other'));
  } finally { w.close(); }
});

// Bug it catches (#4616): paused projects rendered in a separate trailing loop as "<repo> paused" below all Foreman
// lines instead of on each project's own Foreman line.
test('/pulse shows each paused project on its Foreman line or its own line when no Foreman covers it', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    startPulse(w);
    const css = w.document.createElement('style');
    css.textContent = read('units.css');
    w.document.head.append(css);
    const rule = selector => [...css.sheet.cssRules].find(r => r.selectorText === selector)?.style;
    assert.equal(rule('.strip, .strip .inline')?.flexWrap, 'wrap');
    assert.equal(rule('.strip, .strip .inline')?.rowGap, '4px');
    assert.equal(rule('.strip .inline > .tag')?.flex, '0 0 auto');
    assert.equal(rule('.strip .inline > .tag')?.whiteSpace, 'nowrap');

    const labels = el => Array.from(el.children, child => child.textContent);
    const data = full();
    const { machine } = data.panels;
    machine.data.projects.push({ repo: 'other', mode: 'pause', state: 'paused', used: 0, cap: 2 });
    machine.data.foremen[0].waiter = { state: 'listening' };
    machine.data.foremen.push({ projects: ['other'], held: true, waiter: { state: 'listening' } });
    // Two Foremen, second project paused: tag sits on the second line only, with follow-ups and bugs kept intact.
    machine.data.foremen[0].pluginBugs = 1;
    deliver(w, data);
    const strip = w.document.querySelector('.strip');
    assert.deepEqual(Array.from(strip.querySelectorAll('.foreman'), labels), [
      ['sample', 'Foreman listening'],
      ['other', 'Foreman listening', 'Paused'],
    ]);
    assert.equal(strip.querySelectorAll('.foreman')[1].querySelectorAll('.tag.warn')[0]?.textContent, 'Paused');
    assert.equal((strip.textContent.match(/paused/gi) || []).length, 1);
    assert.match(strip.textContent, /follow-ups 1 \(/);
    assert.deepEqual([...strip.querySelectorAll('button')].map(b => b.textContent), ['! 1 bug']);

    // One Foreman covering two projects (with a duplicate entry): tag names the paused project once.
    machine.data.foremen = [{ projects: ['sample', 'other', 'other'], held: true, waiter: { state: 'listening' } }];
    next(w, data);
    const shared = labels(w.document.querySelector('.strip .grow'));
    assert.deepEqual(shared.slice(0, 2), ['Foreman listening', 'other paused']);
    assert.equal(w.document.querySelectorAll('.strip .foreman').length, 0);
    assert.equal((w.document.querySelector('.strip').textContent.match(/paused/gi) || []).length, 1);

    // Paused project with no Foreman line gets its own line beside another Foreman.
    machine.data.foremen = [{ projects: ['sample'], held: true, waiter: { state: 'listening' } }];
    next(w, data);
    assert.deepEqual(Array.from(w.document.querySelectorAll('.strip .foreman'), labels), [
      ['other', 'Paused'],
    ]);
    assert.equal(w.document.querySelector('.strip .foreman .tag.warn')?.textContent, 'Paused');

    // With no Foremen at all, the paused project still gets its own line after "No Foreman data".
    machine.data.foremen = [];
    next(w, data);
    assert.equal(w.document.querySelector('.strip .grow > :first-child')?.textContent, 'No Foreman data');
    assert.deepEqual(Array.from(w.document.querySelectorAll('.strip .foreman'), labels), [
      ['other', 'Paused'],
    ]);
  } finally { w.close(); }
});

// Bug it catches (#3622): degraded or expired Foreman delivery rendered manual Copy wake and Copy terminal command
// buttons in both /pulse and the Board's Machine panel, and appended .foreman-waiting into /pulse's status strip.
for (const pulse of [false, true]) {
  test(`${pulse ? '/pulse' : 'Board'} refresh shows Foreman delivery status without Copy wake or Copy terminal command buttons`, () => {
    const w = pulse ? pulseDom('https://example.com/pulse') : v2();
    try {
      if (pulse) startPulse(w);
      else shown(w, 'machine');
      const data = full(), summaries = ['first', 'blocked `card`'];
      function check(monitoring, delivery, pendingSummary, label, send = next) {
        data.panels.machine.data.foremen[0].delivery = { monitoring, delivery, pendingSummary, pendingCount: pendingSummary.length };
        send(w, data);
        const row = w.document.querySelector(pulse ? '.strip' : '.foreman.row');
        assert.ok(row.textContent.includes(label), row.textContent);
        assert.equal(row.querySelectorAll('.output-copy').length, 0);
        assert.doesNotMatch(row.textContent, /Copy wake|Copy terminal command/);
        const list = row.querySelector('.foreman-waiting');
        if (pulse) {
          assert.equal(list, null, '/pulse status strip must stay free of .foreman-waiting');
          assert.equal(row.querySelectorAll('button').length, 0);
          return;
        }
        assert.ok(row.textContent.includes(pendingSummary.length ? `${pendingSummary.length} waiting on it` : 'nothing waiting on it'), row.textContent);
        if (!pendingSummary.length) return assert.equal(list, null);
        const items = [...list.querySelectorAll(':scope > li')];
        assert.deepEqual(items.map(li => li.textContent), ['first', 'blocked card']);
        assert.equal(items[1].querySelector('code')?.textContent, 'card');
        assert.equal(list.querySelector('button'), null);
      }
      check('running', 'armed', [], 'Watching', deliver);
      check('running', 'missing', [], 'Watching · Chat disconnected');
      check('running', 'missing', summaries, '2 wakes waiting');
      check('expired', 'missing', summaries, 'Monitoring stopped · 2 wakes saved');
      if (pulse) {
        // With pluginBugs and waiting wakes together, /pulse keeps only the bug button and no .foreman-waiting list.
        Object.assign(data.panels.machine.data.foremen[0], {
          pluginBugs: 1,
          delivery: { monitoring: 'running', delivery: 'missing', pendingSummary: [summaries[0]], pendingCount: 1 },
        });
        next(w, data);
        const strip = w.document.querySelector('.strip');
        assert.deepEqual([...strip.querySelectorAll('button')].map(b => b.textContent), ['! 1 bug']);
        assert.equal(strip.querySelector('.foreman-waiting'), null);
        assert.equal(strip.querySelectorAll('.output-copy').length, 0);
        delete data.panels.machine.data.foremen[0].pluginBugs;
      }
      check('running', 'armed', [], 'Watching');
    } finally {
      w.close();
    }
  });
}

test('/pulse guards the current target and count, and reopens evidence without stale lines or shots', async () => {
  const w = pulseDom('https://example.com/pulse/');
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
    mockFeed(w, (s) => { feed = s; });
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
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const update = () => feed.emit('snapshot', data);
    update();
    await settle();
    assert.equal(doc.querySelector('a').href, 'https://example.com/index.html', '/pulse/ must link back to the Board root');
    const press = key => doc.dispatchEvent(new w.KeyboardEvent('keydown', { key }));
    const click = name => {
      const el = [...doc.querySelectorAll('main button, main a, dialog button')].find(b => b.textContent === name);
      assert.ok(el, name);
      el.click();
    };
    const check = async (action, args = [], repo = 'sample', { undo = false } = {}) => {
      assert.doesNotMatch($('#notice').textContent, /Sending/);
      if (undo) {
        assert.match($('#notice').textContent, /Pausing|Resuming|Releasing/);
      } else {
        const running = [...doc.querySelectorAll('button.is-run')];
        assert.equal(running.length, 1, `expected one running button for ${action}`);
        assert.equal(running[0].getAttribute('aria-busy'), 'true');
        assert.ok(running[0].querySelector('.af-ring'));
      }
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
    await check('resume', [], 'sample', { undo: true });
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
    await check('resume', [], null, { undo: true });
    await twice('Push landed l', 'l', 'full-test', ['push']);
    await twice('Push now n', 'n', 'push-now');
    // Bug it catches: a push whose tests do not end had no way past them here, or the first press did not say so.
    board.data.unpushed.forEach((x, i) => { x.sha = String(i).repeat(40); });
    Object.assign(board.data, { pushing: { stage: 'tests', sha: 'abc' } });
    update();
    click('Push anyway w');
    assert.match($('#notice').textContent, /push 2 landed commits with no tests\. The tests did not end\./);
    assert.equal(posts.length, 0);
    press('w');
    await check('push-anyway', ['1'.repeat(40)]);
    delete board.data.pushing;
    update();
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
          await check('release', [target], 'sample', { undo: true });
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
    // Equal PR numbers must not share a confirmation. The second Push must post its own repo.
    $('.tab[data-tab=board]').click();
    const sectionButtons = id => [...doc.querySelectorAll('main [data-act="' + id + '"]')];
    assert.equal(sectionButtons('push-now').length, 1, 'idle project has no push button');
    Object.assign(board.data.others.widgetshop, {
      unpushed: [{}], landingPr: { number: 12 }, remoteCi: { mode: 'on', state: 'red' },
    });
    update();
    assert.ok($('#dock [data-act="push-now"]').hidden && $('#dock [data-act="merge-pr"]').hidden);
    assert.match($('#pause').title, /sample/);
    const pushes = sectionButtons('push-now');
    assert.deepEqual(pushes.map(b => b.textContent), ['Push now (2)', 'Push now (1)']);
    pushes[1].click();
    assert.equal(pushes[1].textContent, 'Confirm push');
    pushes[1].click();
    await check('push-now', [], 'widgetshop');
    const merges = sectionButtons('merge-pr');
    assert.equal(merges[0].title, '');
    assert.match(merges[1].title, /Remote checks failed/);
    merges[0].click();
    assert.deepEqual(merges.map(b => b.textContent), ['Confirm merge', 'Merge PR #12']);
    merges[1].click();
    assert.equal(posts.length, 0);
    assert.equal(merges[1].textContent, 'Confirm merge');
    assert.match($('#notice').textContent, /widgetshop · Merge PR #12 · Remote checks failed/);
    $('.tab[data-tab=actions]').click();
    assert.equal(sectionButtons('push-now').length, 2);
    assert.equal(sectionButtons('merge-pr').length, 2);
    delete board.data.others;
    update();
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
    // A focused blocked row must not send the Actions tab's Push shortcut for l.
    assert.equal($('[data-act="retry-land"]'), null);
    blocked.canLand = true;
    update();
    $('[data-need-card$="3354"]').focus();
    await twice('Land it l', 'l', 'retry', ['3354', '--land']);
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
    // Asking the Foreman used to leave the owner with no way to retry.
    Object.assign(blocked, { push: true, name: 'Push', fix: { card: blocked.card, state: 'blocked' }, unpushed: [] });
    update();
    click('Ask the Foreman a');
    await check('ask-push', [blocked.card]);
    assert.match($('.owned[data-need-card]').textContent, /With the Foreman since/);
    await twice('Retry the fix r', null, 'retry', [blocked.card]);
  } finally { w.close(); }
});

test('/pulse keeps open details live and long rows reachable across project panel updates', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = s => doc.querySelector(s);
    const snapshot = full(Date.now()), p = snapshot.panels;
    const machine = p.machine.data, board = p.board.data;
    p.health.data.limit = { usedPct: 44, timeLeftSec: 183600 };
    // /pulse now reads BELT_RULES.weeklyMeters (guard/limits resetsAt) rather than limit.timeLeftSec alone.
    p.board.data.guard.resetsAt = new Date(Date.now() + 183660 * 1000).toISOString();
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
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', snapshot);
    const update = id => feed.emit('panel', { id, part: p[id] });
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
    const activity = [...doc.querySelectorAll('.row')].find(r => r.textContent.includes(command));
    assert.equal(activity.title, card.live.action);
    activity.closest('summary').click();
    assert.equal(activity.closest('details[open]').querySelector('code').textContent, card.live.action);
    update('belt');
    assert.equal($('details[open] summary[title] + code').textContent, card.live.action);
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
  const w = pulseDom('https://example.com/pulse?project=sample');
  try {
    const snapshot = full();
    snapshot.panels.machine.data.foremen = [
      { projects: ['other'], held: false },
      { projects: ['group', 'sample'], held: true, waiter: { state: 'listening' },
        watchers: [{ name: 'conveyor', state: 'up' }, { name: 'limit', state: 'down' }] },
    ];
    // Freeze the page scripts before units.js appends its data.js fallback.
    for (const script of [...w.document.scripts]) {
      w.eval(read(script.getAttribute('src').slice(1)));
    }
    deliver(w, snapshot);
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
  const w = pulseDom('https://dash.test/pulse?project=two');
  try {
    const doc = w.document, $ = (selector) => doc.querySelector(selector);
    const key = 'conveyor-board-layout-2';
    w.localStorage.setItem(key, JSON.stringify({ density: 'compact' }));
    w.matchMedia = () => ({ matches: false });
    const posts = [];
    w.fetch = async (url, options) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      if (url === '/me') return { ok: true, status: 200 };
      assert.equal(url, '/control');
      assert.equal(options.method, 'POST');
      posts.push(JSON.parse(options.body));
      return { ok: true };
    };
    let feed;
    mockFeed(w, (s) => { feed = s; });
    const emit = (type, data) => feed.emit(type, data);
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    let now = 0;
    w.Date.now = () => now;
    const picked = [];
    w.HTMLElement.prototype.scrollIntoView = function () { picked.push(this.id); };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    assert.equal(feed.url, 'wss://dash.test/ws/feed?repo=two');
    assert.deepEqual(w.eventSources, [], 'an EventSource per /units tab would exhaust HTTP connections');
    await settle(); // Read actions.json before the first dock click.
    const snapshot = full(), { board, machine, metrics } = snapshot.panels;
    const cards = (n) => Array.from({ length: n }, (_, issue) => ({ issue: issue + 1, title: 'Second project' }));
    const repo = 'two';
    const record = { repo, control: { mode: 'run' }, todayUsd: 142.8, queue: cards(3), waits: cards(2), landed: cards(14), unpushed: cards(2) };
    record.queue[0].title = 'Fix `pulse.html` link';
    board.data.others = { two: record };
    machine.data.projects.push({ repo, belt: cards(4), needs: cards(2), todayParts: [
      { name: 'Cards', usd: 1200.5, estimate: 1, leftOut: 0, partial: false },
      { name: 'Lanes', usd: Number.NaN, estimate: 0, leftOut: 1, partial: false },
    ] });
    machine.data.foremen = [{ projects: [repo], held: true, waiter: { state: 'listening' } }];
    metrics.data.records.push({ repo, rates: { h24: { cardsPerHour: 1.42, usdPerHour: 6.18 } } });
    emit('snapshot', snapshot);
    assert.equal($('.foremen').children[3].textContent, 'listening');
    assert.equal($('.top-metric').textContent, '1.42/h · $6.18/h');
    assert.equal($('.top-spend').textContent, '$142.80');
    // Bug it catches (E3): Pulse reimplemented money()/costSplitText(), omitting ~, commas and rejecting NaN differently.
    assert.equal($('.top-spend').title, 'Cards ~$1,200.50 · Lanes no price (1 call has no price)');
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
    click('Push 2', 'board');
    assert.deepEqual(picked, ['pick', 'pick', 'push']);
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
    feed.onclose();
    await settle();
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
    assert.equal(spend(), '$145.00', 'late data.js must not overwrite WebSocket');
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

// Bug it catches (#3550): scoped WebSocket snapshot and panel events send empty board.others and tests.others, so /pulse
// opened with no ?project= lost every non-steered project's queue, pick, push and test map unless it hydrates and
// refreshes them via GET /part using partRevs and revsRun.
test('/pulse without ?project= hydrates all projects via GET /part and preserves or refreshes them across scoped WebSocket events', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const fetches = [];
    let widgetQueueTitle = 'Widget v1 pick', widgetSources = 11;
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      fetches.push(url);
      if (url === '/part?repo=widgetshop&tab=board') {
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
    mockFeed(w, (s) => { feed = s; });
    const emit = (type, data) => feed.emit(type, data);
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    assert.equal(feed.url, 'wss://example.com/ws/feed');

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
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=board', '/part?repo=widgetshop&tab=tests']);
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
    assert.deepEqual(fetches.splice(0), ['/part?repo=widgetshop&tab=board']);
    assert.match($('main').textContent, /Widget v2 pick/);

    // Server restart (new revsRun 'run-b', revs reset to 1) invalidates cached widgetshop parts and re-fetches both.
    widgetQueueTitle = 'Widget run-b pick';
    widgetSources = 19;
    emit('snapshot', scoped('run-b', 1, 1, 1, 'Sample run-b pick'));
    await settle(); await settle();
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=board', '/part?repo=widgetshop&tab=tests']);
    assert.match($('main').textContent, /Widget run-b pick/);
    assert.match($('#machine').textContent, /19 src · 7 tests/);
  } finally {
    w.close();
  }
});

// Bug it catches (units.js:149): /pulse without ?project= turned non-OK GET /part replies into null and dropped
// rejected fetches with no fault mark, then re-sent the failing request on every later snapshot or panel event.
test('/pulse without ?project= surfaces failed GET /part faults without re-sending on later events and clears on recovery', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const fetches = [];
    let boardMode = 'ok', testsMode = 'missing';
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      fetches.push(url);
      if (url === '/part?repo=widgetshop&tab=board') {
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
    mockFeed(w, (s) => { feed = s; });
    const emit = (type, data) => feed.emit(type, data);
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));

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
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=board', '/part?repo=widgetshop&tab=tests']);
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
    assert.deepEqual(fetches.splice(0), ['/part?repo=widgetshop&tab=board']);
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
    assert.deepEqual(fetches.splice(0).sort(), ['/part?repo=widgetshop&tab=board', '/part?repo=widgetshop&tab=tests']);
    assert.equal(faults().length, 0, 'all fault marks clear once all parts succeed');
    assert.match($('main').textContent, /Widget recovered pick/);
  } finally {
    w.close();
  }
});

// Bug it catches (#3626): pulse.html loaded a blocking /data.js before WebSocket and fallback() appended ?Date.now(),
// defeating ETag/304 caching and allowing a hung initial WebSocket stream to never fall back or a late data.js to overwrite WebSocket.
test('/pulse boots via WebSocket without a /data.js tag, falls back without ?Date.now() on timeout, and rejects late data.js', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document;
    assert.equal(doc.querySelector('script[src="/data.js"]'), null, 'pulse.html must not include a blocking /data.js tag');
    let feed, nextId = 1;
    const timeouts = new Map();
    w.setTimeout = (fn, ms) => { const id = nextId++; timeouts.set(id, { fn, ms }); return id; };
    w.clearTimeout = (id) => timeouts.delete(id);
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));

    assert.equal(feed.url, 'wss://example.com/ws/feed');
    assert.equal(pending(w, 'data.js'), null, 'WebSocket startup must not fetch data.js immediately');
    assert.equal(timeouts.size, 1, 'WebSocket startup must arm a bounded initial-data fallback timeout');

    // Firing the initial-data timeout falls back to a clean data.js URL (no ?Date.now() cache buster).
    const [initTimeout] = [...timeouts.values()];
    timeouts.clear();
    initTimeout.fn();
    const tag = pending(w, 'data.js');
    assert.ok(tag, 'timeout must append fallback data.js script');
    assert.equal(tag.getAttribute('src'), 'data.js', 'fallback data.js must omit ?Date.now() so ETag/304 works');

    // If WebSocket delivers a snapshot and then drops while that earlier data.js is still in flight, late data.js must be dropped.
    const sseData = full();
    sseData.panels.board.data.todayUsd = 77;
    feed.emit('open');
    feed.emit('snapshot', sseData);
    assert.equal(doc.querySelector('.top-spend').textContent, '$77.00');
    feed.onclose();
    const staleFile = full();
    staleFile.panels.board.data.todayUsd = 11;
    w.DASH = staleFile;
    tag.dispatchEvent(new w.Event('load'));
    assert.equal(doc.querySelector('.top-spend').textContent, '$77.00', 'in-flight data.js from before WebSocket must not overwrite WebSocket after a drop');
    const dropped = feed;
    for (const timer of [...timeouts.values()]) if (timer.ms <= 3000) timer.fn();
    assert.notEqual(feed, dropped, 'a brief drop must reconnect before the 15 s poll');
  } finally {
    w.close();
  }
});

// Bug it catches (#3626): event: updated, non-Pulse panel events, and off-tab Pulse panel events tore down and replaced
// <main> DOM instead of preserving DOM identity while updating header, #machine drawer, and elapsed times in place.
test('/pulse preserves <main> DOM on updated, non-Pulse, and off-tab panels while updating chrome, drawer, and ages in place', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    let now = Date.parse('2026-12-17T00:10:00Z'), feed;
    w.Date.now = () => now;
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const emit = (type, data) => feed.emit(type, data);

    const snap = full(now);
    snap.updatedAt = new Date(now).toISOString();
    snap.panels.belt.data.cards[0].pickedAt = new Date(now - 300000).toISOString();
    snap.panels.lanes.data.records[0].fast.run = { active: false, lastAt: new Date(now - 120000).toISOString() };
    snap.panels.board.data.fullTest = { command: true, last: { state: 'passed', ended: new Date(now - 600000).toISOString() } };
    emit('snapshot', snap);

    const anchor = $('label.mx-row');
    assert.ok(anchor);
    assert.equal($('label.mx-row .col-age').textContent, '5 min');

    // event: updated updates updated timestamp and in-place elapsed ages without replacing <main>.
    now += 120000;
    emit('updated', { updatedAt: new Date(now).toISOString() });
    assert.equal($('label.mx-row'), anchor, 'event: updated must not replace <main> DOM');
    assert.equal($('#sse-age').textContent, '0s');
    assert.equal($('label.mx-row .col-age').textContent, '7 min', 'card age must stay fresh in place');
    assert.match($('main').textContent, /4 min ago/, 'lane elapsed time must stay fresh in place');

    // Non-Pulse panel events (rules, cost, declined, bench, belt3d) must not replace <main>.
    for (const id of ['rules', 'cost', 'declined', 'bench', 'belt3d']) {
      emit('panel', { id, rev: 2, part: { error: null, data: { changed: true } }, updatedAt: new Date(now).toISOString() });
      assert.equal($('label.mx-row'), anchor, `non-Pulse panel ${id} must not replace <main> DOM`);
    }

    // Off-tab Pulse panels on Board tab (metrics, health, tests) update header/#machine without replacing <main>.
    snap.panels.metrics.data.records[0].rates = { h24: { cardsPerHour: 3.5, usdPerHour: 9.25 } };
    emit('panel', { id: 'metrics', rev: 2, part: snap.panels.metrics });
    assert.equal($('label.mx-row'), anchor, 'metrics panel must not replace <main> DOM');
    assert.equal($('.top-metric').textContent, '3.50/h · $9.25/h');

    snap.panels.health.data.limit = { usedPct: 62, timeLeftSec: 7200 };
    // /pulse now reads BELT_RULES.weeklyMeters, which prefers per-project health.limits over health.limit.
    snap.panels.health.data.limits[0].pct = 62;
    emit('panel', { id: 'health', rev: 2, part: snap.panels.health });
    assert.equal($('label.mx-row'), anchor, 'health panel must not replace <main> DOM');
    assert.match($('#machine').textContent, /62%/);

    snap.panels.tests.data.testMap = { state: 'made', sources: 99, tests: 42, age: 0 };
    emit('panel', { id: 'tests', rev: 2, part: snap.panels.tests });
    assert.equal($('label.mx-row'), anchor, 'tests panel without fault change must not replace <main> DOM');
    assert.match($('#machine').textContent, /99 src · 42 tests/);

    // release panel redraws the Board tab so the GitHub Actions band stays live.
    emit('panel', { id: 'release', rev: 2, part: snap.panels.release });
    assert.notEqual($('label.mx-row'), anchor, 'release panel on Board tab must redraw <main>');

    // On Actions tab, suite elapsed time stays fresh in place on updated, and landed/lanes panels leave <main> intact.
    $('.tab[data-tab="actions"]').click();
    const actionsBand = $('main .band');
    assert.match($('main').textContent, /passed 12 min ago/);
    now += 180000;
    emit('updated', { updatedAt: new Date(now).toISOString() });
    assert.equal($('main .band'), actionsBand, 'event: updated on Actions tab must not replace <main>');
    assert.match($('main').textContent, /passed 15 min ago/, 'suite age must stay fresh in place');
    snap.panels.landed.data.byRepo = { sample: { count: 12 } };
    emit('panel', { id: 'landed', rev: 2, part: snap.panels.landed });
    assert.equal($('main .band'), actionsBand, 'landed panel on Actions tab must not replace <main>');
    assert.equal($('.tab[data-tab="landed"] .cnt').textContent, '12', 'header/tab count still updates on off-tab panel');
  } finally {
    w.close();
  }
});

// Bug it catches (#3626): consecutive WebSocket panel bursts ran full synchronous redraws per event instead of coalescing into
// one requestAnimationFrame, and switching tabs before the frame could draw stale state if pending dirty state was not flushed.
test('/pulse coalesces burst WebSocket panel events into one requestAnimationFrame and flushes pending state on tab click', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    let feed, nextFrame = 1;
    const rafs = new Map();
    w.requestAnimationFrame = (fn) => { const id = nextFrame++; rafs.set(id, fn); return id; };
    w.cancelAnimationFrame = (id) => rafs.delete(id);
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const emit = (type, data) => feed.emit(type, data);
    const runFrames = () => { for (const [id, fn] of [...rafs.entries()]) { rafs.delete(id); fn(); } };

    let draws = 0;
    const origDraw = w.UNITS.draw;
    w.UNITS.draw = (...args) => { draws += 1; return origDraw(...args); };

    const snap = full();
    emit('snapshot', snap);
    assert.equal(draws, 0, 'snapshot waits for animation frame when requestAnimationFrame is present');
    assert.equal(rafs.size, 1);
    runFrames();
    assert.equal(draws, 1);

    // Three panel events in one burst coalesce into a single frame and a single UNITS.draw call.
    draws = 0;
    snap.panels.belt.data.cards[0].title = 'Burst belt';
    snap.panels.lanes.data.records[0].fast.ahead = 23;
    snap.panels.landed.data.cards[0].title = 'Burst landed';
    emit('panel', { id: 'belt', rev: 2, part: snap.panels.belt });
    emit('panel', { id: 'lanes', rev: 2, part: snap.panels.lanes });
    emit('panel', { id: 'landed', rev: 2, part: snap.panels.landed });
    assert.equal(rafs.size, 1, 'burst panel events must queue only one frame');
    assert.equal(draws, 0);
    runFrames();
    assert.equal(draws, 1, 'burst panel events must coalesce into a single redraw');
    assert.match($('main').textContent, /Burst belt.*Burst landed.*23 ahead/);

    // Clicking a tab while an off-tab panel update is queued flushes fresh state immediately.
    snap.panels.landed.data.cards[0].title = 'Queued before click';
    emit('panel', { id: 'landed', rev: 3, part: snap.panels.landed });
    assert.equal(rafs.size, 1);
    $('.tab[data-tab="landed"]').click();
    assert.equal(rafs.size, 0, 'tab click cancels the redundant pending frame');
    assert.match($('main').textContent, /Queued before click/);
  } finally {
    w.close();
  }
});

// Bug it catches (#3626): hidden /pulse tabs kept redrawing on WebSocket events, writing #sse-age every second, and polling
// data.js every 15s instead of pausing until visibilitychange makes the tab visible again.
test('/pulse pauses redraws, age ticks, and fallback polling while hidden and flushes once when visible', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    let now = Date.parse('2026-12-17T00:10:00Z'), feed;
    w.Date.now = () => now;
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const emit = (type, data) => feed.emit(type, data);

    let draws = 0;
    const origDraw = w.UNITS.draw;
    w.UNITS.draw = (...args) => { draws += 1; return origDraw(...args); };

    const snap = full(now);
    snap.updatedAt = new Date(now).toISOString();
    snap.panels.board.data.pushing = { stage: 'hook', started: snap.updatedAt, updated: snap.updatedAt };
    emit('snapshot', snap);
    assert.equal(draws, 1);
    assert.equal($('#sse-age').textContent, '0s');

    // Hide the tab: WebSocket panel events, 1s age ticks, and error/15s fallback polling must do no DOM work or data.js fetches.
    seen(w, false);
    draws = 0;
    now += 20000;
    snap.panels.board.data.queue[0].title = 'Hidden update';
    emit('panel', { id: 'board', rev: 2, part: snap.panels.board, updatedAt: new Date(now).toISOString() });
    w.intervals.find((t) => t.ms === 1000).fn();
    assert.equal(draws, 0, 'hidden tab must not redraw on WebSocket panel event');
    assert.doesNotMatch($('main').textContent, /Hidden update/);
    assert.equal($('#sse-age').textContent, '0s', 'hidden tab must not write #sse-age');

    feed.onclose();
    refresh(w);
    assert.equal(pending(w, 'data.js'), null, 'hidden tab must not append fallback data.js');

    // Showing the tab again flushes the deferred redraw once and runs the missed fallback poll once.
    now += 5000;
    seen(w, true);
    assert.equal(draws, 1, 'visibilitychange must flush deferred redraw once');
    assert.match($('main').textContent, /Hidden update/);
    assert.equal($('#sse-age').textContent, '5s');
    const tag = pending(w, 'data.js');
    assert.ok(tag, 'visibilitychange must run missed fallback data.js fetch once offline');
    assert.equal(tag.getAttribute('src'), 'data.js');
    now += 60000;
    tag.onerror();
    assert.match($('#source').textContent, /Cannot reach the build machine/);
    assert.equal($('[data-push-updated]').textContent, '', 'a failed Board read must not blame the push');
  } finally {
    w.close();
  }
});

// Bug it catches (#3627): pulse.html loaded the 6 full-Board ct-*.css sheets, /parts/app-layout.js, and
// /panels/needs.js, and units.css lacked the folded .why-code/.why-block/.chip/.ico styles and system-dark fallback.
test('/pulse loads only units.css and shared parts/needs-actions.js with strict CSP and standalone styling', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document;
    const csp = doc.querySelector('meta[http-equiv="Content-Security-Policy"]')?.getAttribute('content') || '';
    assert.match(csp, /default-src 'none'/);
    assert.match(csp, /script-src 'self'/);
    assert.match(csp, /style-src 'self'/);
    assert.doesNotMatch(csp, /unsafe-inline/);

    const links = [...doc.querySelectorAll('link[rel="stylesheet"]')].map((l) => l.getAttribute('href'));
    assert.deepEqual(links, ['/units.css']);

    const srcs = [...doc.scripts].map((s) => s.getAttribute('src'));
    assert.ok(!srcs.includes('/parts/app-layout.js'), 'pulse.html must not load /parts/app-layout.js');
    assert.ok(!srcs.includes('/panels/needs.js'), 'pulse.html must not load /panels/needs.js');
    const na = srcs.indexOf('/parts/needs-actions.js'), ua = srcs.indexOf('/parts/units-actions.js');
    assert.ok(na >= 0 && ua > na, 'pulse.html must load /parts/needs-actions.js before /parts/units-actions.js');

    // System-dark fallback applies when matchMedia reports dark and no theme is stored.
    w.matchMedia = () => ({ matches: true });
    let feed;
    mockFeed(w, (s) => { feed = s; });
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    assert.equal(doc.documentElement.dataset.theme, 'dark');
    assert.equal(typeof w.DASH_APP.needActions?.fixOf, 'function');
    assert.equal(typeof w.DASH_APP.needActions?.isPart, 'function');

    // jsdom has no layout and does not evaluate prefers-color-scheme media queries: inspect units.css rules directly
    // plus computed styles for elements emitted by DASH_APP.text.fill and the evidence drawer.
    const cssText = read('units.css');
    assert.match(cssText, /@media\s*\(prefers-color-scheme:\s*dark\)\s*\{\s*:root:not\(\[data-theme\]\)/);
    assert.match(cssText, /:root\[data-theme="light"\]\s*\{\s*color-scheme:\s*light;/);
    const style = doc.createElement('style');
    style.textContent = cssText;
    doc.head.append(style);
    const snap = full();
    snap.panels.board.data.queue[0].title = '[P1] Fix `units.css` [likely]';
    feed.emit('snapshot', snap);
    const code = doc.querySelector('#pick + .row code.why-code');
    const chip = doc.querySelector('#pick + .row .chip');
    const ico = chip?.querySelector('svg.ico');
    assert.ok(code && chip && ico, 'rendered title must contain .why-code, .chip, and svg.ico');
    assert.equal(w.getComputedStyle(code).fontStyle, 'italic');
    assert.equal(w.getComputedStyle(chip).display, 'inline-flex');
    assert.equal(w.getComputedStyle(ico).width, '9px');
    assert.equal(w.getComputedStyle(ico).fill, 'none');
    const why = doc.createElement('div');
    why.className = 'why-block';
    doc.body.append(why);
    assert.equal(w.getComputedStyle(why).borderLeftWidth, '3px');
  } finally {
    w.close();
  }
});

// Bug it catches (#3629): /pulse clipped the dock behind mobile browser bars (100vh without 100dvh or safe-area
// inset), clipped Machine/tabs/header on narrow screens, scrolled the drawer header and Close button out of view on
// tall logs, overflowed wide drawer screenshots (min-width: 100%), and crushed narrow Build Matrix, Landed, and
// screenshot layouts.
test('/pulse mobile and narrow layout keeps dock, tabs, pinned open-only drawer, responsive images, and scoped row breakpoints', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s), cs = (el) => w.getComputedStyle(el);
    // jsdom has no layout or media-query viewport matching; load the exact pulse.html stylesheet cascade so
    // computed styles and parsed CSSOM media rules verify cascade precedence (ct-shell.css -> units.css) and rules.
    const unitsCss = read('units.css');
    let unitsSheet = null;
    for (const link of [...doc.querySelectorAll('link[rel="stylesheet"]')]) {
      const href = link.getAttribute('href').slice(1);
      const style = doc.createElement('style');
      style.textContent = href === 'units.css' ? unitsCss : read(href);
      doc.head.append(style);
      if (href === 'units.css') unitsSheet = style.sheet;
    }
    assert.ok(unitsSheet, 'pulse.html must load units.css');

    const scrolled = [];
    w.HTMLElement.prototype.scrollIntoView = function (opts) {
      scrolled.push([this.dataset?.tab || this.id, opts && { block: opts.block, inline: opts.inline }]);
    };
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    let feed;
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));

    const snap = full();
    snap.panels.landed.data.byRepo = { sample: { count: 9 } };
    snap.panels.landed.data.cards = Array.from({ length: 6 }, (_, i) => ({
      ...snap.panels.landed.data.cards[0], card: 'c' + i, issue: 100 + i, title: 'Landed ' + i,
    }));
    const waiting = snap.panels.needs.data.cards.waiting[0];
    waiting.patch = 'patch';
    waiting.shots = {
      patch: 'patch',
      baseCommit: '4958fb6aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      shots: [{ file: 'a'.repeat(40) + '.png', beforeFile: 'b'.repeat(40) + '.png', caption: 'top bar' }],
    };
    feed.emit('snapshot', snap);

    // 100vh fallback + 100dvh shell, safe-area dock padding, wrapping .dock-acts (overriding ct-shell.css flex-shrink: 0),
    // and horizontally scrollable .tabs with flex: 1 0 auto tabs.
    const topRule = (selector) => {
      for (const rule of unitsSheet.cssRules) {
        if (rule.type === 1 && rule.selectorText?.split(',').some((s) => s.trim() === selector)) return rule.style;
      }
      return null;
    };
    assert.match(unitsCss, /\.shell\s*\{[^}]*height:\s*100vh;[^}]*height:\s*100dvh;/s);
    assert.equal(topRule('.shell')?.height, '100dvh');
    assert.equal(topRule('.dock')?.paddingBottom, 'max(5px, env(safe-area-inset-bottom))');
    assert.equal(cs($('.dock-acts')).flexWrap, 'wrap');
    assert.equal(cs($('.dock-acts')).flexShrink, '1');
    assert.equal(cs($('.tabs')).overflowX, 'auto');
    assert.equal(cs($('.tabs')).scrollbarWidth, 'none');
    assert.equal(cs($('.tab')).flexGrow, '1');
    assert.equal(cs($('.tab')).flexShrink, '0');
    assert.equal(cs($('.tab')).flexBasis, 'auto');

    // Keyboard tab shortcuts (1-5) keep the selected tab scrolled into view horizontally.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: '5' }));
    assert.equal($('.tab.active').dataset.tab, 'landed');
    assert.deepEqual(scrolled.at(-1), ['landed', { block: 'nearest', inline: 'nearest' }]);
    // Scoped .landed-row class applies only to Landed card rows, not the "+N more" summary or other .row items.
    const landedRows = [...doc.querySelectorAll('.row.landed-row')];
    assert.equal(landedRows.length, 6);
    const moreRow = [...doc.querySelectorAll('.row')].find((r) => r.textContent.includes('+3 more'));
    assert.ok(moreRow && !moreRow.classList.contains('landed-row'));

    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: '1' }));
    assert.equal($('.tab.active').dataset.tab, 'board');
    assert.deepEqual(scrolled.at(-1), ['board', { block: 'nearest', inline: 'nearest' }]);
    assert.equal(doc.querySelectorAll('.row.landed-row').length, 5);
    assert.ok(!$('#pick + .row').classList.contains('landed-row'), 'Pick order .row must stay free of .landed-row');
    // Build Matrix preserves checkbox input, col-age, and matching header/body 5th-child Title alignment.
    const mxHead = $('.mx-row.head'), mxBody = $('label.mx-row');
    assert.equal(cs(mxBody).position, 'relative');
    assert.ok(mxHead.children[2].classList.contains('col-age'));
    assert.ok(mxBody.children[2].classList.contains('col-age'));
    assert.equal(mxHead.children[4].textContent, 'Title');
    assert.ok(mxBody.children[4].classList.contains('grow'));
    assert.equal(mxBody.querySelector('input[type="checkbox"]').type, 'checkbox');

    // Open-only flex .unit-drawer[open]: closed dialog must not become display: flex; open drawer pins header and fits img.
    const closedDrawer = doc.createElement('dialog');
    closedDrawer.className = 'unit-drawer';
    doc.body.append(closedDrawer);
    assert.notEqual(cs(closedDrawer).display, 'flex', 'closed .unit-drawer must never get display: flex');
    closedDrawer.remove();

    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: '4' }));
    const shots = [...doc.querySelectorAll('.shots .shot')];
    assert.equal(shots.length, 2);
    assert.ok(shots[0].textContent.startsWith('Before'));
    assert.ok(shots[1].textContent.startsWith('After'));
    shots[0].click();
    const drawer = $('dialog.unit-drawer');
    assert.ok(drawer && drawer.open);
    assert.equal(cs(drawer).display, 'flex');
    assert.equal(cs(drawer).flexDirection, 'column');
    assert.equal(cs(drawer).overflow, 'hidden');
    assert.equal(cs(drawer.querySelector(':scope > .controls')).flexShrink, '0');
    const drawerBody = drawer.querySelector('.drawer-body');
    assert.equal(cs(drawerBody).flexGrow, '1');
    assert.equal(cs(drawerBody).minHeight, '0px');
    assert.equal(cs(drawerBody).overflow, 'auto');
    const img = drawerBody.querySelector('img');
    assert.equal(cs(img).display, 'block');
    assert.equal(cs(img).width, '100%');
    assert.equal(cs(img).maxWidth, '100%');
    assert.equal(cs(img).height, 'auto');
    assert.notEqual(cs(img).minWidth, '100%');
    drawer.querySelector('button').click();
    assert.equal($('dialog.unit-drawer'), null);

    // Verify narrow-screen and coarse-pointer @media rules from parsed CSSOM in units.css.
    assert.equal(mediaRule(unitsSheet, '(max-width: 400px)', '.top-main')?.flexWrap, 'wrap');
    assert.equal(mediaRule(unitsSheet, '(max-width: 400px)', '.top-right')?.flexWrap, 'wrap');
    for (const sel of ['.tab', '.dock-btn', '.cbtn', '.ico-btn']) {
      assert.equal(mediaRule(unitsSheet, '(pointer: coarse)', sel)?.minHeight, '36px', `${sel} touch target`);
    }
    assert.equal(mediaRule(unitsSheet, '(width < 440px)', '.col-age')?.display, 'none');
    assert.equal(mediaRule(unitsSheet, '(width < 440px)', '.mx-row')?.gridTemplateColumns, '62px 78px 46px minmax(0px, 1fr)');
    assert.equal(mediaRule(unitsSheet, '(width < 360px)', '.mx-row')?.gridTemplateColumns, '62px 78px minmax(0px, 1fr)');
    assert.equal(mediaRule(unitsSheet, '(width < 360px)', '.mx-row > :nth-child(5)')?.gridColumn, '1 / -1');
    assert.equal(mediaRule(unitsSheet, '(max-width: 430px)', '.landed-row')?.gridTemplateColumns, '54px 1fr auto');
    assert.equal(mediaRule(unitsSheet, '(max-width: 430px)', '.pb-item')?.gridTemplateColumns, '58px 1fr');
    assert.equal(mediaRule(unitsSheet, '(width < 400px)', '.shots')?.gridTemplateColumns, 'minmax(0px, 1fr)');
  } finally {
    w.close();
  }
});

// Bug it catches (#3628): units-board.js sent every plain leaf span through text.fill() with an extra .title-line
// wrapper or hand-copied app-text.js's bare-path regex, and units-actions.js ran text.fill() on raw log text or
// rendered debugger prose as raw text without code spans and chips.
test('/pulse fast-paths plain leaf spans and raw logs while keeping rich formatting for code, tags, paths, debuggers, and findings', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    const blocked = data.panels.needs.data.cards.blocked[0];
    blocked.repoUrl = 'https://github.com/example/sample';
    blocked.tail = 'FAIL line 1 `raw` [P1] <script>\nSee .claude/scripts/__tests__/dashboard_stream.test.py:212';
    blocked.reason = '[P1] Broken `guard` at .claude/scripts/dashboard_stream.py:318';
    data.panels.board.data.queue = [
      { issue: 42, title: 'Plain ready title', priority: 'P2' },
      { issue: 43, title: 'Fix `pulse.html` link' },
      { issue: 44, title: '[P1] [likely] Check tag chip' },
      { issue: 45, title: 'Check src/app/main.js:128 line' },
      { issue: 46, title: "Don`t break 3/5 at 12:34" },
    ];
    data.panels.landed = {
      data: {
        byRepo: { sample: { count: 1 } },
        cards: [{
          repo: 'sample', card: 'c-99', issue: 99, title: 'Landed plain',
          usd: 1.2, time: '2026-12-17T00:05:00Z', rounds: [{ round: 1, verdict: 'GO' }],
        }],
      },
    };
    let feed;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      if (url.startsWith('/debug?')) return { ok: true, json: () => ({ debuggers: [{ text: 'debug `raw` [likely]\nline 2' }] }) };
      if (url.startsWith('/excerpts?')) return { ok: true, json: () => ({ excerpts: [] }) };
      return { ok: true, json: () => ({ items: [] }) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));

    const filled = [];
    const origFill = w.DASH_APP.text.fill;
    w.DASH_APP.text.fill = function (...args) {
      filled.push(args[1]);
      return origFill.apply(this, args);
    };

    feed.emit('snapshot', data);
    await settle();

    // Plain leaf spans (including lone backtick, slash, or colon without a BARE path) skip text.fill() and .title-line.
    for (const plain of ['1.', '#42', '$1.20', '✓', 'GO r1', 'Build matrix', 'Plain ready title',
      "Don`t break 3/5 at 12:34", 'Landed plain', 'P2', '']) {
      assert.ok(!filled.includes(plain), `plain leaf "${plain}" must skip text.fill()`);
    }
    const pickRows = [...doc.querySelectorAll('#pick ~ .row')];
    assert.equal(pickRows[0].querySelector('.ident').textContent, '#42');
    assert.equal(pickRows[0].querySelector('.ident .title-line'), null, 'plain leaf span must not wrap in .title-line');
    assert.equal(pickRows[0].querySelector('.grow .title-line'), null, 'plain title must not wrap in .title-line');
    assert.equal(pickRows[0].querySelector('.tag.subdued:not(.pick-repo)').childNodes.length, 0, 'empty tag span must stay :empty');

    // Strings with backticks, tags, or bare paths still delegate to text.fill() and keep rich nodes.
    assert.ok(filled.includes('Fix `pulse.html` link'));
    assert.equal(pickRows[1].querySelector('code.why-code')?.textContent, 'pulse.html');
    assert.ok(filled.includes('[P1] [likely] Check tag chip'));
    assert.deepEqual([...pickRows[2].querySelectorAll('.chip[data-tag]')].map((c) => c.dataset.tag), ['P1', 'likely']);
    assert.ok(filled.includes('Check src/app/main.js:128 line'));
    assert.equal(pickRows[3].querySelector('code.why-code')?.textContent, 'src/app/main.js:128');

    // Fast path follows app-text.js's exported BARE pattern rather than a hand-copied regex.
    const origBare = w.DASH_APP.text.BARE;
    assert.ok(origBare instanceof w.RegExp, 'app-text.js must export BARE');
    try {
      filled.length = 0;
      w.DASH_APP.text.BARE = /CUSTOM:\d+/g;
      data.panels.board.data.queue[0].title = 'See CUSTOM:9 here';
      feed.emit('snapshot', data);
      await settle();
      assert.ok(filled.includes('See CUSTOM:9 here'), 'fast path must consult text.BARE directly');
    } finally {
      w.DASH_APP.text.BARE = origBare;
    }

    // Raw log drawer skips text.fill() for raw log output while formatting debugger report prose with code spans and chips.
    $('.tab[data-tab="needs"]').click();
    const click = (label) => {
      const el = [...doc.querySelectorAll('main a, dialog button')].find((b) => b.textContent === label);
      assert.ok(el, label);
      el.click();
    };
    filled.length = 0;
    click('log: c4-3354.test');
    await settle();
    assert.ok(filled.every((s) => !s.includes('FAIL line 1')),
      'raw log output must not pass through text.fill()');
    assert.ok(filled.some((s) => s.includes('Debug run-1\ndebug `raw` [likely]\nline 2')),
      'debugger report prose must keep rich formatting via text.fill()');
    const logBlocks = [...doc.querySelectorAll('.drawer-body .why-block > .mono')];
    assert.equal(logBlocks.length, 2);
    assert.equal(logBlocks[0].textContent, blocked.tail);
    assert.equal(logBlocks[0].querySelector('code, .chip, script'), null);
    assert.equal(logBlocks[1].querySelector('code.why-code')?.textContent, 'raw');
    assert.equal(logBlocks[1].querySelector('.chip[data-tag="likely"]')?.dataset.tag, 'likely');
    assert.equal($('.drawer-body .why-block').textContent, blocked.tail + '\nDebug run-1\ndebug raw Likely\nline 2');
    click('Close');

    // Raw test tail fallback skips text.fill() while preserving pathTools Copy Path and GitHub link.
    filled.length = 0;
    click('test: dashboard_stream.test.py:212');
    await settle();
    assert.ok(filled.every((s) => !s.includes('FAIL line 1')), 'raw test tail fallback must skip text.fill()');
    assert.equal($('.drawer-body .why-block .mono').textContent, blocked.tail);
    assert.equal($('dialog a').href, 'https://github.com/example/sample/blob/HEAD/.claude/scripts/__tests__/dashboard_stream.test.py#L212');
    click('Close');

    // Finding drawer keeps rich formatting (code spans, chips) and pathTools links.
    filled.length = 0;
    click('finding: dashboard_stream.py:318');
    await settle();
    assert.ok(filled.includes(blocked.reason), 'finding drawer must keep rich formatting via text.fill()');
    assert.deepEqual([...$('.drawer-body .why-block').querySelectorAll('code.why-code')].map((c) => c.textContent),
      ['guard', '.claude/scripts/dashboard_stream.py:318']);
    assert.equal($('.drawer-body .why-block .chip[data-tag="P1"]')?.dataset.tag, 'P1');
    assert.equal($('dialog a').href, 'https://github.com/example/sample/blob/HEAD/.claude/scripts/dashboard_stream.py#L318');
    click('Close');
  } finally {
    w.close();
  }
});

// Bug it catches (#3628): Needs card thumbnails assigned img.src without loading="lazy" or decoding="async" and
// cloned the thumbnail node into the full-size drawer, while .shot img lacked stable placeholder dimensions.
test('/pulse lazy-loads Needs thumbnails before src assignment, keeps drawer shots immediate, and sizes .shot img', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    let feed;
    mockFeed(w, (s) => { feed = s; });
    const srcDesc = Object.getOwnPropertyDescriptor(w.HTMLImageElement.prototype, 'src');
    const srcWrites = [];
    Object.defineProperty(w.HTMLImageElement.prototype, 'src', {
      configurable: true,
      get() { return srcDesc.get.call(this); },
      set(value) {
        srcWrites.push({ el: this, loading: this.loading, decoding: this.decoding, src: value });
        return srcDesc.set.call(this, value);
      },
    });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    $('.tab[data-tab="needs"]').click();

    const thumbs = [...doc.querySelectorAll('.shot img')];
    assert.equal(thumbs.length, 2);
    assert.equal(srcWrites.length, 2);
    for (const write of srcWrites) {
      assert.equal(write.loading, 'lazy', 'thumbnail loading="lazy" must be set before src');
      assert.equal(write.decoding, 'async', 'thumbnail decoding="async" must be set before src');
      assert.match(write.src, /^\/shot\?/);
    }

    // Simulate browser IDL attribute reflection on the thumbnail; opening the drawer must create a fresh immediate img.
    const firstBtn = doc.querySelector('.shot');
    const firstThumb = thumbs[0];
    firstThumb.setAttribute('loading', 'lazy');
    firstThumb.setAttribute('decoding', 'async');
    srcWrites.length = 0;
    firstBtn.click();
    const drawerImg = $('dialog img');
    assert.ok(drawerImg);
    assert.equal(srcWrites.length, 1, 'drawer screenshot must build a fresh img instead of cloning thumbnail attributes');
    assert.equal(srcWrites[0].loading, undefined, 'drawer screenshot must stay immediate (non-lazy)');
    assert.equal(srcWrites[0].decoding, undefined, 'drawer screenshot must not inherit async decoding');
    assert.equal(drawerImg.getAttribute('loading'), null);
    assert.equal(drawerImg.getAttribute('decoding'), null);
    assert.equal(drawerImg.getAttribute('src'), firstThumb.getAttribute('src'));
    assert.equal(drawerImg.alt, firstThumb.alt);

    // jsdom has no layout. Check the thumbnail sizing rules that reserve placeholder height before lazy load.
    const style = doc.createElement('style');
    style.textContent = read('units.css');
    doc.head.append(style);
    const cs = w.getComputedStyle(firstThumb);
    assert.equal(cs.width, '100%');
    assert.equal(cs.aspectRatio, '16 / 10');
    assert.equal(cs.objectFit, 'contain');
  } finally {
    w.close();
  }
});

// Bug it catches (#3717): framed /pulse left Open full Board and Edit on Board links in the same browsing context,
// replacing the embedded Pulse pane with the full Board instead of opening a new tab.
for (const framed of [false, true]) {
  test(`/pulse ${framed ? 'framed' : 'standalone'} ${framed ? 'opens' : 'keeps'} full-Board links ${framed ? 'in a new tab' : 'in the same tab'}`, () => {
    let parent, w;
    if (framed) {
      parent = new JSDOM('<iframe id="f"></iframe>', { url: 'https://example.com/terminal', runScripts: 'outside-only' }).window;
      w = parent.document.getElementById('f').contentWindow;
      w.document.open();
      w.document.write(read('pulse.html'));
      w.document.close();
      pageVisibility(w);
    } else {
      w = pulseDom('https://example.com/pulse/');
    }
    try {
      assert.equal(w.self !== w.top, framed);
      const doc = w.document, $ = (s) => doc.querySelector(s);
      let feed;
      mockFeed(w, (s) => { feed = s; });
      const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
      for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
      feed.emit('snapshot', data);
      $('.tab[data-tab="actions"]').click();

      const fullBoard = $('a[title="Open full Board"]');
      const editBoard = [...doc.querySelectorAll('main a')].find((a) => a.textContent.includes('Edit on Board'));
      assert.ok(fullBoard, 'Open full Board link must be present');
      assert.ok(editBoard, 'Edit on Board link must be present');
      if (framed) {
        assert.equal(fullBoard.getAttribute('target'), '_blank');
        assert.equal(fullBoard.getAttribute('rel'), 'noopener');
        assert.equal(editBoard.getAttribute('target'), '_blank');
        assert.equal(editBoard.getAttribute('rel'), 'noopener');
      } else {
        assert.equal(fullBoard.getAttribute('target'), null);
        assert.equal(fullBoard.getAttribute('rel'), null);
        assert.equal(editBoard.getAttribute('target'), null);
        assert.equal(editBoard.getAttribute('rel'), null);
      }
    } finally {
      (parent || w).close();
    }
  });
}

// Bug it catches (#3717): /pulse only read theme from localStorage at startup and on its own toggle, so toggling
// theme in /terminal or another tab left /pulse stuck on the old data-theme.
test('/pulse reapplies data-theme live on storage events for conveyor-board-layout-2', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    let prefersDark = false;
    w.matchMedia = () => ({ matches: prefersDark });
    mockFeed(w, () => {});
    for (const script of [...w.document.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const root = w.document.documentElement;
    assert.equal(root.dataset.theme, 'light');

    const emit = (key, storageArea = w.localStorage) => {
      w.dispatchEvent(new w.StorageEvent('storage', { key, storageArea }));
    };

    w.localStorage.setItem(STORE, JSON.stringify({ theme: 'dark' }));
    emit(STORE);
    assert.equal(root.dataset.theme, 'dark');

    // Events for another key or sessionStorage must not override the active theme.
    w.localStorage.setItem('other-key', JSON.stringify({ theme: 'light' }));
    emit('other-key');
    assert.equal(root.dataset.theme, 'dark');
    w.sessionStorage.setItem(STORE, JSON.stringify({ theme: 'light' }));
    emit(STORE, w.sessionStorage);
    assert.equal(root.dataset.theme, 'dark');

    w.localStorage.setItem(STORE, JSON.stringify({ theme: 'light' }));
    emit(STORE);
    assert.equal(root.dataset.theme, 'light');

    // system theme and malformed/removed/cleared entries fall back to prefers-color-scheme.
    prefersDark = true;
    w.localStorage.setItem(STORE, JSON.stringify({ theme: 'system' }));
    emit(STORE);
    assert.equal(root.dataset.theme, 'dark');

    prefersDark = false;
    w.localStorage.setItem(STORE, '{not-json');
    emit(STORE);
    assert.equal(root.dataset.theme, 'light');

    prefersDark = true;
    w.localStorage.removeItem(STORE);
    emit(STORE);
    assert.equal(root.dataset.theme, 'dark');

    prefersDark = false;
    emit(null);
    assert.equal(root.dataset.theme, 'light');
  } finally {
    w.close();
  }
});

function loadPulseWithLocation(url, { meHandler } = {}) {
  const w = pulseDom(url);
  const at = new URL(url);
  const went = [];
  const loc = {
    href: at.href, origin: at.origin, protocol: at.protocol,
    pathname: at.pathname, search: at.search, hash: at.hash,
    assign: (to) => went.push(to), replace: (to) => went.push(to),
  };
  const streams = [], intervals = [];
  w.intervals = intervals;
  w.setInterval = (fn, ms) => intervals.push({ fn, ms });
  mockFeed(w, (s) => streams.push(s));
  const meCalls = [];
  w.fetch = (reqUrl, opts) => {
    if (reqUrl === '/actions.json') return Promise.resolve({ ok: true, json: () => JSON.parse(read('actions.json')) });
    if (reqUrl === '/me') {
      meCalls.push({ url: reqUrl, opts });
      return Promise.resolve().then(() => meHandler());
    }
    return Promise.reject(new Error(`unexpected fetch ${reqUrl}`));
  };
  // jsdom's location.assign cannot be replaced, so units.js runs with a window proxy matching dashboard-view.login.test.mjs.
  w.pulseWindow = new Proxy(w, {
    get: (t, k) => {
      if (k === 'location') return loc;
      const v = Reflect.get(t, k);
      return typeof v === 'function' && !/^[A-Z]/.test(String(k)) ? v.bind(t) : v;
    },
  });
  for (const script of [...w.document.scripts]) {
    const src = script.getAttribute('src').slice(1);
    const code = read(src);
    if (src === 'units.js') w.eval(`(function (window) {\n${code}\n}(pulseWindow));`);
    else w.eval(code);
  }
  return { w, went, streams, meCalls };
}

// Bug it catches (#3790): standalone /pulse had no auth check on WebSocket error/close, so after session expiry or device
// revocation it looped forever on 401 /events and 302 /data.js instead of redirecting to /login?next=...
test('/pulse redirects to /login?next=... on 401 /me after WebSocket error/close and stops looping', async () => {
  let resolveMe;
  const ctx = loadPulseWithLocation('https://example.com/pulse?project=two', {
    meHandler: () => new Promise((resolve) => { resolveMe = resolve; }),
  });
  const { w, went, streams, meCalls } = ctx;
  try {
    const feed = streams[0];
    assert.equal(feed.url, 'wss://example.com/ws/feed?repo=two');

    // Duplicate WebSocket errors while /me is in flight send only one /me probe and append no data.js.
    feed.readyState = 3;
    feed.onclose();
    feed.onclose();
    await settle();
    assert.equal(meCalls.length, 1);
    assert.deepEqual({ ...meCalls[0].opts }, { cache: 'no-store' });
    assert.equal(pending(w, 'data.js'), null, 'must not fetch data.js while checking auth');

    // A 401 from /me (session expired or device revoked) closes WebSocket, redirects with ?next=, and suppresses data.js.
    resolveMe({ ok: false, status: 401, redirected: false, url: 'https://example.com/me' });
    await settle();
    assert.deepEqual(went, ['/login?next=%2Fpulse%3Fproject%3Dtwo']);
    assert.equal(feed.closed, true);
    assert.equal(pending(w, 'data.js'), null);

    // Subsequent 15s polls and visibility changes must not reconnect, re-probe /me, or poll data.js.
    refresh(w);
    seen(w, false);
    seen(w, true);
    await settle();
    assert.equal(streams.length, 1);
    assert.equal(meCalls.length, 1);
    assert.equal(pending(w, 'data.js'), null);
  } finally {
    w.close();
  }
});

// Bug it catches (#3790): auth probes that follow a 302 redirect to /login?next=... must trigger logout redirect, while
// transient /me 200, 500, and network failures must not redirect and must still fall back to data.js.
for (const [label, meHandler, shouldRedirect] of [
  ['redirect to /login?next=...', () => ({ ok: true, status: 200, redirected: true, url: 'https://example.com/login?next=%2Fme' }), true],
  ['off-origin /login redirect', () => ({ ok: true, status: 200, redirected: true, url: 'https://other.example/login' }), false],
  ['200 ok', () => ({ ok: true, status: 200, redirected: false, url: 'https://example.com/me' }), false],
  ['500 error', () => ({ ok: false, status: 500, redirected: false, url: 'https://example.com/me' }), false],
  ['network failure', () => Promise.reject(new TypeError('offline')), false],
]) {
  test(`/pulse WebSocket error with /me ${label} ${shouldRedirect ? 'redirects to /login?next=...' : 'falls back to data.js'}`, async () => {
    const ctx = loadPulseWithLocation('https://example.com/pulse', { meHandler });
    try {
      ctx.streams[0].onclose();
      await settle();
      await settle();
      if (shouldRedirect) {
        assert.deepEqual(ctx.went, ['/login?next=%2Fpulse'], label);
        assert.equal(pending(ctx.w, 'data.js'), null, label);
      } else {
        assert.deepEqual(ctx.went, [], label);
        assert.ok(pending(ctx.w, 'data.js'), `${label} must fall back to data.js`);
      }
    } finally {
      ctx.w.close();
    }
  });
}

// Bug it catches (#3790, #3626): WebSocket failure while hidden must defer the /me probe until visibilitychange shows the tab,
// then redirect on 401 without fetching data.js.
test('/pulse defers /me auth check while hidden and redirects when shown again', async () => {
  const ctx = loadPulseWithLocation('https://example.com/pulse/', {
    meHandler: () => ({ ok: false, status: 401, redirected: false, url: 'https://example.com/me' }),
  });
  try {
    seen(ctx.w, false);
    ctx.streams[0].readyState = 3;
    ctx.streams[0].onclose();
    await settle();
    assert.equal(ctx.meCalls.length, 0, 'hidden tab must not probe /me');
    assert.deepEqual(ctx.went, []);
    assert.equal(pending(ctx.w, 'data.js'), null);

    seen(ctx.w, true);
    await settle();
    await settle();
    assert.equal(ctx.meCalls.length, 1);
    assert.deepEqual(ctx.went, ['/login?next=%2Fpulse%2F']);
    assert.equal(pending(ctx.w, 'data.js'), null);
  } finally {
    ctx.w.close();
  }
});

function pickSectionRows(head) {
  const rows = [];
  for (let el = head.nextElementSibling; el && !el.classList.contains('band'); el = el.nextElementSibling) {
    if (el.classList.contains('row')) rows.push(el);
  }
  return rows;
}

function pickBoardFixture(repo, { queue, followId, waitFor, heldIssue, push } = {}) {
  return {
    repo,
    control: { mode: 'run' },
    queue: queue === undefined ? [{ issue: 101, title: 'Ready issue', priority: 'P1', retried: repo === 'sample' }] : queue,
    cards: [{ card: followId, cardKind: 'followup', title: 'Follow-up card' }],
    open: { umbrellas: [{ issue: 201, done: 1, all: 3, inFlight: [202] }] },
    waits: [{ issue: 301, waitsFor: [waitFor] }],
    skipped: [],
    held: heldIssue ? [{ issue: heldIssue }] : [],
    unpushed: [],
    ...push,
  };
}

// Bug it catches (#4033): picks() placed g.repo only in the Pick order heading, so after scrolling past the heading
// nothing showed which project a ready, follow-up, parent, wait, Queue not read or counts row belonged to.
test('/pulse Pick order tags every row with its own project when more than one project is shown', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document;
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const pushTime = new Date(Date.now() - 120000).toISOString();
    const snapshot = full();
    const sample = pickBoardFixture('sample', {
      followId: 'c-fu-sample', waitFor: 302, heldIssue: 401,
      push: { pushLast: { sha: 'abcdef1234567', ok: true, time: pushTime } },
    });
    const widget = pickBoardFixture('widgetshop', {
      followId: 'c-fu-widget', waitFor: 303, heldIssue: 402,
      push: { pushLast: { sha: '1234567abcdef', ok: true, time: pushTime } },
    });
    snapshot.panels.board.data = { ...snapshot.panels.board.data, ...sample, repos: ['sample', 'widgetshop'], others: { widgetshop: widget } };
    snapshot.panels.machine.data.projects = [
      { repo: 'sample', mode: 'run', used: 0, cap: 2 },
      { repo: 'widgetshop', mode: 'run', used: 0, cap: 2 },
    ];
    deliver(w, snapshot);

    const heads = [...doc.querySelectorAll('.band')].filter((b) => b.querySelector('.band-title')?.textContent === 'Pick order');
    assert.equal(heads.length, 2);
    for (const [idx, repo, followId, sha] of [
      [0, 'sample', 'c-fu-sample', 'abcdef1'],
      [1, 'widgetshop', 'c-fu-widget', '1234567'],
    ]) {
      assert.match(heads[idx].textContent, new RegExp(`${repo} · 1 ready · 1 wait`));
      const rows = pickSectionRows(heads[idx]);
      assert.equal(rows.length, 5, repo);
      const [readyRow, followRow, parentRow, waitRow, infoRow] = rows;
      for (const [r, identText] of [[readyRow, '#101'], [followRow, followId], [parentRow, '#201'], [waitRow, '#301']]) {
        const ident = r.querySelector('.ident');
        assert.equal(ident?.textContent, identText, repo);
        const tag = ident.nextElementSibling;
        assert.ok(tag?.classList.contains('tag') && tag.classList.contains('subdued') && tag.classList.contains('pick-repo'), repo);
        assert.equal(tag.textContent, repo);
        assert.ok(tag.nextElementSibling?.classList.contains('grow'), repo);
      }
      const tag = infoRow.firstElementChild;
      assert.ok(tag.matches('.tag.subdued.pick-repo'));
      assert.equal(tag.textContent, repo);
      assert.match(infoRow.textContent, /follow-ups: 1 next · 0 held · held back: 1 held/);
      const push = doc.querySelectorAll('.pb-head')[idx];
      assert.equal(push.previousElementSibling.textContent, 'Push' + repo + ' · nothing waits');
      assert.ok(push.textContent.startsWith('Pushed' + sha));
      const other = repo === 'sample' ? 'widgetshop' : 'sample';
      for (const r of rows) {
        assert.equal(r.querySelectorAll('.pick-repo').length, 1, repo);
        assert.ok(!r.textContent.includes(other), `${repo} row must not carry ${other}`);
      }
    }

    // An in-flight push stays above Pick order even when the queue is unread.
    snapshot.panels.board.data.others.widgetshop = pickBoardFixture('widgetshop', {
      queue: null, followId: 'c-fu-widget', waitFor: 303,
      push: { pushing: { sha: '9999999abcdef', stage: 'pre-push' } },
    });
    next(w, snapshot);
    const widgetHead = [...doc.querySelectorAll('.band')].filter((b) => b.querySelector('.band-title')?.textContent === 'Pick order')[1];
    const widgetRows = pickSectionRows(widgetHead);
    const notReadRow = widgetRows.find((r) => r.textContent.includes('Queue not read'));
    assert.ok(notReadRow && notReadRow.firstElementChild?.classList.contains('pick-repo'));
    assert.equal(notReadRow.firstElementChild.textContent, 'widgetshop');
    assert.ok(doc.querySelectorAll('.pb-head')[1].textContent.includes('Pushingpre-push'));

    // jsdom has no layout. Check the units.css rules that keep the full project tag on one line and keep P1 inside a narrow pane.
    const style = doc.createElement('style');
    style.textContent = read('units.css');
    doc.head.append(style);
    const firstRow = pickSectionRows(doc.querySelector('#pick'))[0];
    const repoTag = firstRow.querySelector('.pick-repo');
    const prioTag = firstRow.querySelector('.tag.warn');
    assert.equal(w.getComputedStyle(firstRow).justifyContent, 'flex-start');
    assert.equal(w.getComputedStyle(firstRow).flexWrap, 'wrap');
    assert.equal(w.getComputedStyle(repoTag).flexGrow, '0');
    assert.equal(w.getComputedStyle(repoTag).flexShrink, '0');
    assert.equal(w.getComputedStyle(repoTag).maxWidth, 'none');
    assert.equal(w.getComputedStyle(repoTag).whiteSpace, 'nowrap');
    assert.equal(w.getComputedStyle(prioTag).flexShrink, '0');
    assert.equal(w.getComputedStyle(prioTag).whiteSpace, 'nowrap');
    // jsdom does not evaluate width media queries: check the narrow-pane CSSOM rule that moves .grow to its own full-width line (E1).
    const pickGrow = mediaRule(style.sheet, '(width < 420px)', '.row.pick-row > .grow');
    assert.equal(pickGrow?.order, '10');
    assert.equal(pickGrow?.flexGrow, '1');
    assert.equal(pickGrow?.flexShrink, '0');
    assert.equal(pickGrow?.flexBasis, '100%');
  } finally {
    w.close();
  }
});

// A running push used to sit under Pick order and replace each landing's cost.
// When Pulse shows only one project, Pick order rows must carry no project tag.
test('/pulse Pick order omits project tags when one project is shown and live push progress keeps the open fold', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document;
    let feed;
    mockFeed(w, s => { feed = s; });
    w.fetch = async url => {
      assert.equal(url, '/actions.json');
      return { ok: true, json: () => JSON.parse(read('actions.json')) };
    };
    startPulse(w);
    await settle();
    const snapshot = full();
    const cards = Array.from({ length: 8 }, (_, i) => ({
      repo: 'sample', card: 'c' + i, time: new Date().toISOString(), name: 'Main is red (8780ccf)',
      title: 'Fix `run`', usd: 1.25, pushed: false, track: { steps: [...Array(5), { state: 'now' }] },
    }));
    snapshot.panels.landed.data.cards = cards;
    snapshot.panels.board.data = {
      ...snapshot.panels.board.data,
      ...pickBoardFixture('sample', {
        followId: 'c-fu-one', waitFor: 302, heldIssue: 401,
        push: { unpushed: cards, pushing: { cards, started: new Date().toISOString(),
          files: { chosen: ['a', 'b'], done: ['a'], failed: [] } } },
      }),
      repos: ['sample'],
      others: {},
    };
    snapshot.panels.machine.data.projects = [{ repo: 'sample', mode: 'run', used: 0, cap: 2 }];
    feed.emit('snapshot', snapshot);

    const head = doc.querySelector('#pick');
    assert.ok(head && !head.textContent.includes('sample'));
    assert.equal(doc.querySelector('[data-kpi="push"] .v').textContent, '8');
    assert.equal(doc.querySelectorAll('.pb-head').length, 1);
    assert.match(doc.querySelector('.pb-head').textContent, /Testing1 of 2 test files · 0 to check again/);
    assert.equal(doc.querySelector('.pb-bar progress').position, 0.5);
    const fold = head.previousElementSibling;
    assert.equal(fold.open, false);
    assert.equal(fold.querySelector('summary').textContent, 'In this push 8');
    fold.querySelector('summary').click();
    assert.equal(fold.open, true);
    assert.equal(fold.querySelectorAll('.pb-item').length, 8);
    assert.equal(fold.querySelector('.ident').textContent, 'Fixed main (8780ccf)');
    assert.equal(fold.querySelector('code').textContent, 'run');
    assert.equal(doc.querySelector('.landed-row .cost').textContent, '$1.25');
    assert.equal(doc.querySelector('.landed-row .tag').textContent, 'in this push');
    const rows = pickSectionRows(head);
    assert.equal(rows.length, 5);
    assert.equal(doc.querySelectorAll('.pick-repo').length, 0);
    assert.equal(doc.querySelectorAll('.pick-row').length, 0);
    for (const r of rows) {
      assert.ok(!r.textContent.includes('sample'), `single-project row must not name sample: ${r.textContent}`);
    }
    const part = snapshot.panels.board, push = part.data.pushing;
    push.files.done.push('b');
    push.files.failed.push('b');
    push.updated = new Date(Date.now() - 180000).toISOString();
    feed.emit('panel', { id: 'board', rev: 2, part });
    assert.equal(doc.querySelector('.pb-bar progress'), null);
    assert.match(doc.querySelector('.pb-head').textContent, /2 of 2 test files · 1 to check again.*No sign from the push for 3 min/);
    assert.equal(doc.querySelector('.pb-fold[open]'), fold);
    let now = Date.now();
    w.Date.now = () => now;
    push.stage = 'retry';
    push.updated = new Date(now).toISOString();
    push.files = { chosen: ['b'], done: [], failed: [], now: 'b', started: new Date(now - 599000).toISOString() };
    feed.emit('panel', { id: 'board', rev: 3, part });
    assert.equal(doc.querySelector('.pb-bar progress').position, 0);
    assert.match(doc.querySelector('.pb-fact').textContent, /Now: b, 9 min/);
    now += 1000;
    w.intervals.find(t => t.ms === 1000).fn();
    assert.match(doc.querySelector('.pb-fact').textContent, /Now: b, 10 min/);
    assert.doesNotMatch(doc.querySelector('.pb-head').textContent, /No sign/);
    part.data.streamLive = false;
    part.data.unreachable = true;
    push.updated = new Date(now - 180000).toISOString();
    push.stage = 'search';
    push.files = { chosen: ['a', 'b'], done: ['a'], failed: ['a', 'b'] };
    feed.emit('panel', { id: 'board', rev: 4, part });
    w.intervals.find(t => t.ms === 1000).fn();
    assert.match(doc.querySelector('.pb-head').textContent, /Cannot reach the build machine/);
    assert.doesNotMatch(doc.querySelector('.pb-head').textContent, /No sign from the push/);
    assert.deepEqual(Array.from(doc.querySelectorAll('.pb-fact .mono'), el => el.textContent), ['a', 'b']);
    part.data.streamLive = true;
    part.data.unreachable = false;
    push.stage = 'hook';
    feed.emit('panel', { id: 'board', rev: 5, part });
    assert.match(doc.querySelector('.pb-head').textContent, /No sign from the push/);
    assert.match(doc.querySelector('.pb-head').textContent, /Push to GitHub/);
    assert.equal(doc.querySelector('.pb-bar'), null);
    // A push-only refresh must replace the hook with a link, then remove it on merge.
    const url = 'https://example.com/pull/42';
    Object.assign(part.data, { pushing: null, unpushed: [], packLandAs: 'pr', landingPr: { number: 42, cards: 8, url } });
    feed.emit('panel', { id: 'board', rev: 6, part });
    assert.equal(doc.querySelector('.pb-head a').href, url);
    assert.equal(doc.querySelector('#dock [data-act="merge-pr"]').hidden, false);
    Object.assign(part.data, { landingPr: null, landingMerged: { number: 42, merged: new Date().toISOString() } });
    feed.emit('panel', { id: 'board', rev: 7, part });
    assert.equal(doc.querySelector('.pb-head a'), null);
    assert.match(doc.querySelector('.pb-head').textContent, /Merged/);
    assert.equal(doc.querySelector('#dock [data-act="merge-pr"]').hidden, true);
  } finally {
    w.close();
  }
});

// Bug it catches (#4788): one waiting landing took the pull request and its link out of the Push section.
test('/pulse Push section links the pull request to merge in the last row before the folds', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document;
    let feed;
    mockFeed(w, s => { feed = s; });
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const snapshot = full(), url = 'https://example.com/pull/4701';
    Object.assign(snapshot.panels.board.data, { pushing: null, unpushed: [{ card: 'c1', title: 'One' }],
      packLandAs: 'pr', packPrMerge: 'release', landingPr: { number: 4701, cards: 58, url } });
    feed.emit('snapshot', snapshot);
    assert.match(doc.querySelector('.pb-head').textContent, /1 landing waits for the next push/);
    const last = doc.querySelector('.pb-fold').previousElementSibling;
    assert.equal(last.className, 'row pb-fact');
    assert.equal(last.textContent, 'To merge#4701, 58 cards · Release');
    assert.equal(last.querySelector('a').href, url);
    assert.equal(last.querySelector('a').textContent, '#4701, 58 cards');
  } finally {
    w.close();
  }
});

// Bug it catches (#4510 E1, E15): pulse.html did not load belt-rules.js or board-seats.js (Weekly drew only Claude),
// and a failed Antigravity refresh showed percentage and error without Old reading or age.
test('/pulse Weekly field renders Claude, Codex and Antigravity limits in order', () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    let feed;
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...w.document.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    const data = full(Date.now()), h = data.panels.health.data;
    h.limits = [{ repo: 'sample', account: null, uses: ['build'], pct: 68, readAt: new Date().toISOString(), email: 'noreply-a@example.com' }];
    h.limit.codex = { usedPct: 34, readAt: new Date().toISOString(), resetsAt: new Date(Date.now() + 86400000).toISOString() };
    h.limit.antigravity = { readAt: new Date().toISOString(), error: null, groups: [
      { name: 'Gemini Models', usedPct: 4.55, resetsAt: new Date(Date.now() + 86400000).toISOString(), fiveHour: null },
    ] };
    feed.emit('snapshot', data);
    w.document.querySelector('#dock-details').click();
    const bars = Array.from(w.document.querySelectorAll('#machine progress'), (p) => p.getAttribute('aria-label'));
    assert.deepEqual(bars, ['Claude 68%', 'Codex 34%', 'Antigravity 5%']);
    h.limit.antigravity = { readAt: new Date(Date.now() - 5 * 60000).toISOString(), error: 'timeout', groups: [
      { name: 'Gemini Models', usedPct: 4.55, resetsAt: new Date(Date.now() + 86400000).toISOString(), fiveHour: null },
    ] };
    feed.emit('panel', { id: 'health', rev: 2, part: data.panels.health });
    assert.match(w.document.querySelector('#machine').textContent, /Antigravity 5% · Old reading 5 min ago · timeout/);
    // Bug it catches (#4510 E4): web Pulse showed Not read when Antigravity's weekly bucket expired and only 5h was live.
    h.limit.antigravity = { readAt: new Date().toISOString(), error: null, groups: [
      { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: { usedPct: 80, end: new Date(Date.now() + 3600000).toISOString() } },
    ] };
    feed.emit('panel', { id: 'health', rev: 3, part: data.panels.health });
    assert.match(w.document.querySelector('#machine').textContent, /Antigravity 80% \(5h\)/);
    assert.doesNotMatch(w.document.querySelector('#machine').textContent, /Antigravity · Not read/);
  } finally {
    w.close();
  }
});

// Bug it catches: Web Pulse omitted the compact remote check warning, View failed run link, or required-check note
// beside Merge the pull request, failed to send merge-pr, or did not redraw when a new snapshot changed remoteCi.
test('/pulse Actions tab and dock show remote check warning beside Merge PR, send merge-pr, and refresh in place', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const doc = w.document, sha = 'a3f9c21000000000000000000000000000000001';
    const runUrl = 'https://github.com/example/app/actions/runs/1002';
    const posts = [];
    let feed;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, opts) => {
      if (url === '/actions.json') return { ok: true, json: async () => JSON.parse(read('actions.json')) };
      if (url === '/control') { posts.push(JSON.parse(opts.body)); return { ok: true, text: async () => 'ok' }; }
      throw new Error(`unexpected fetch ${url}`);
    };
    startPulse(w);
    await settle();
    const data = full(Date.now());
    const b = data.panels.board.data;
    b.repoUrl = 'https://github.com/example/app';
    b.landingPr = { number: 418, url: 'https://github.com/example/app/pull/418', cards: 2 };
    b.remoteCi = { mode: 'on', sha, names: ['ci-gate'], state: 'red', reason: 'ci-gate failed', url: runUrl, checks: [], unpushed: 0 };
    feed.emit('snapshot', data);
    doc.querySelector('[data-tab="actions"]').click();
    const warn = doc.querySelector('.ci-merge-warn');
    assert.ok(warn, 'Actions tab must show remote check warning beside Merge PR');
    assert.equal(warn.dataset.ci, 'red');
    assert.match(warn.textContent, /Remote checks failed/);
    assert.match(warn.textContent, /ci-gate failed on a3f9c21\./);
    assert.match(warn.textContent, /GitHub blocks this only if the check is required there\./);
    const link = warn.querySelector('a.ci-link');
    assert.equal(link.textContent, 'View failed run');
    assert.equal(link.getAttribute('href'), runUrl);
    const mergeDock = doc.querySelector('#dock [data-act="merge-pr"]');
    assert.equal(mergeDock.hidden, false);
    assert.equal(mergeDock.disabled, false);
    assert.match(mergeDock.title, /Remote checks failed/);

    // Arm and confirm merge-pr from the Actions tab while checks are red.
    const btn = warn.querySelector('button[data-act="merge-pr"]');
    btn.click();
    assert.equal(posts.length, 0);
    assert.match(doc.querySelector('#notice').textContent, /Remote checks failed/);
    assert.match(doc.querySelector('#notice').textContent, /GitHub blocks this only if the check is required there\./);
    btn.click();
    await settle();
    assert.equal(posts.length, 1);
    assert.equal(posts[0].action, 'merge-pr');
    assert.deepEqual(posts[0].args, ['418']);

    // Feed refresh red -> pending -> green updates the warning without reloading.
    b.remoteCi = { ...b.remoteCi, state: 'pending', url: 'https://github.com/example/app/actions/runs/1003' };
    feed.emit('panel', { id: 'board', rev: 2, part: data.panels.board });
    assert.equal(doc.querySelector('.ci-merge-warn').dataset.ci, 'pending');
    assert.equal(doc.querySelector('.ci-merge-warn a.ci-link').textContent, 'View run');
    b.remoteCi = { ...b.remoteCi, state: 'green' };
    feed.emit('panel', { id: 'board', rev: 3, part: data.panels.board });
    assert.equal(doc.querySelector('.ci-merge-warn'), null);
    assert.equal(mergeDock.title, '');
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 slice 3): Pulse card/action buttons lost refusal reasons or progress when the control
// disappeared on a tab switch, or showed legacy Sending… in #notice instead of button feedback.
test('/pulse shows Try again with refusal reason beside the button and retains progress and reasons in #notice across tab switches', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    let feed, finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) return new Promise((r) => { finish = r; });
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();
    $('.tab[data-tab=actions]').click();

    const btn = $('[data-act="pause"][data-token*="sample"]');
    btn.click();
    assert.equal(btn.classList.contains('is-run'), true);
    assert.equal(btn.textContent, 'Pausing');
    assert.equal($('#notice').hidden, true, '#notice stays hidden while pressed button is visible');

    // Switching tabs hides the pressed button, so #notice shows progress and then the refusal reason.
    $('.tab[data-tab=board]').click();
    assert.equal($('#notice').hidden, false);
    assert.match($('#notice').textContent, /Pausing/);
    finish({ ok: false, text: async () => 'host locked' });
    await settle();
    assert.equal($('#notice').hidden, false);
    assert.match($('#notice').textContent, /host locked/);

    // Returning to Actions shows Try again and the reason beside the button, and keeps #notice in the DOM.
    $('.tab[data-tab=actions]').click();
    assert.equal(doc.querySelector('#notice')?.isConnected, true, '#notice stays connected after toast clears');
    assert.equal(doc.querySelector('#notice')?.hidden, true, '#notice hides when button is visible again');
    const again = $('[data-act="pause"][data-token*="sample"]');
    assert.equal(again.textContent, 'Try again');
    assert.match(again.nextElementSibling?.textContent || '', /host locked/);
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 slice 3 E2/E3): clearing ACT_FEEDBACK after a main redraw copied btn1's onclick onto btn2
// (breaking later clicks on btn2), and re-binding #pause on a snapshot change left stale feedback classes on the dock button.
test('/pulse preserves redrawn .cbtn onclick after ok clear and clears dock button state when re-bound', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    const timers = new Map();
    let tid = 1;
    w.setTimeout = (fn, ms) => { const id = tid++; timers.set(id, { fn, ms }); return id; };
    w.clearTimeout = (id) => { timers.delete(id); };
    let feed, posts = 0, finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) { posts += 1; return new Promise((r) => { finish = r; }); }
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();
    $('.tab[data-tab=actions]').click();

    // E2: press .cbtn, resolve ok, redraw main (detaching btn1 and creating live btn2), expire okTimer, click btn2.
    const btn1 = $('[data-act="pause"][data-token*="sample"]');
    btn1.click();
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    $('.tab[data-tab=board]').click();
    $('.tab[data-tab=actions]').click();
    const btn2 = $('[data-act="pause"][data-token*="sample"]');
    assert.notEqual(btn2, btn1);
    for (const [id, t] of [...timers]) {
      if (t.ms === 2500) { timers.delete(id); t.fn(); }
    }
    assert.equal(btn2.classList.contains('is-ok'), false);
    btn2.click();
    assert.equal(posts, 2, 'redrawn .cbtn keeps its own onclick after clearState');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    for (const [id, t] of [...timers]) {
      if (t.ms === 2500) { timers.delete(id); t.fn(); }
    }

    // E3: press #pause dock button, then change view.action to resume while ok state is active.
    const pauseDock = $('#pause');
    pauseDock.click();
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    assert.equal(pauseDock.classList.contains('is-ok'), true);
    const resumed = JSON.parse(JSON.stringify(data));
    resumed.panels.board.data.control.mode = 'pause';
    feed.emit('panel', { id: 'board', rev: 2, part: resumed.panels.board });
    await settle();
    assert.equal(pauseDock.classList.contains('is-ok'), false, 'dock #pause clears .is-ok on re-bind');
    assert.equal(pauseDock.classList.contains('is-run'), false);
    assert.equal(pauseDock.hasAttribute('aria-busy'), false);
    assert.equal(pauseDock.hasAttribute('data-af-phase'), false);
    assert.equal(pauseDock.style.minWidth, '');
    assert.equal(pauseDock.textContent, '▶ Resume');
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 slice 3 E9): re-binding persistent /pulse dock buttons while a request was still running
// cleared ACT_FEEDBACK state, dropping the accepted result, Undo button, and refusal reason when POST /control ended.
test('/pulse keeps active dock feedback when snapshot changes while POST /control is running', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = singleProjectActions();
    const timers = new Map();
    let tid = 1;
    w.setTimeout = (fn, ms) => { const id = tid++; timers.set(id, { fn, ms }); return id; };
    w.clearTimeout = (id) => { timers.delete(id); };
    let feed, posts = [], finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) {
        posts.push(JSON.parse(options.body));
        return new Promise((r) => { finish = r; });
      }
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();

    // Case 1: #pause in flight while view.action flips pause -> resume; ok result and Undo must still show,
    // and after okTimer expires #pause must re-bind to resume rather than sending a stale pause.
    const pauseDock = $('#pause');
    pauseDock.click();
    assert.equal(pauseDock.classList.contains('is-run'), true);
    const paused = JSON.parse(JSON.stringify(data));
    paused.panels.board.data.control.mode = 'pause';
    feed.emit('panel', { id: 'board', rev: 2, part: paused.panels.board });
    await settle();
    assert.equal(pauseDock.classList.contains('is-run'), true, 'running state survives snapshot flip');
    assert.equal(pauseDock.dataset.act, 'pause', 'deferred bind keeps data-act paired with the running request');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    assert.equal($('#notice').hidden, false);
    assert.match($('#notice').textContent, /pause accepted/);
    assert.equal($('#notice button')?.textContent, 'Undo');
    assert.equal(pauseDock.classList.contains('is-ok'), true);
    for (const [id, t] of [...timers]) {
      if (t.ms === 2500) { timers.delete(id); t.fn(); }
    }
    assert.equal(pauseDock.classList.contains('is-ok'), false);
    assert.equal(pauseDock.textContent, '▶ Resume');
    pauseDock.click();
    assert.equal(posts.at(-1)?.action, 'resume', 're-bound #pause sends resume after okTimer clears');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    for (const [id, t] of [...timers]) {
      if (t.ms === 2500) { timers.delete(id); t.fn(); }
    }

    // Case 2: push-now in flight while view.pending changes 2 -> 3; 500 refusal must still show Try again + reason.
    const pushDock = $('#dock [data-act="push-now"]');
    pushDock.click(); // arm
    pushDock.click(); // confirm
    assert.equal(pushDock.classList.contains('is-run'), true);
    const morePending = JSON.parse(JSON.stringify(paused));
    morePending.panels.board.data.unpushed = [{}, {}, {}];
    feed.emit('panel', { id: 'board', rev: 3, part: morePending.panels.board });
    await settle();
    assert.equal(pushDock.classList.contains('is-run'), true, 'push running state survives pending count change');
    finish({ ok: false, status: 500, text: async () => 'push rejected' });
    await settle();
    assert.equal(pushDock.disabled, false);
    assert.equal(pushDock.textContent, 'Try again');
    assert.match(pushDock.nextElementSibling?.textContent || '', /push rejected/);
    // Bug it catches (#4644 follow-up F6): bind() checked isRunning instead of deferring active non-ok phases,
    // so the next routine panel update after a deferred dock refusal cleared Try again and .af-why while #notice stayed hidden.
    feed.emit('panel', { id: 'belt', rev: 4, part: morePending.panels.belt });
    await settle();
    assert.equal(pushDock.textContent, 'Try again', 'routine panel update preserves deferred dock refusal');
    assert.match(pushDock.nextElementSibling?.textContent || '', /push rejected/);
    assert.equal($('#notice').hidden, true);
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 slice 3 E10): units-actions.js defined its own WORDS table instead of calling
// ACT_FEEDBACK.verbs, reporting wrong done labels for retry-land and merge-pr.
test('/pulse uses shared ACT_FEEDBACK.verbs labels for Land it and Merge PR', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = singleProjectActions();
    data.panels.board.data.landingPr = { number: 418, url: 'https://github.com/example/app/pull/418', cards: 2 };
    data.panels.needs.data.cards.blocked[0].canLand = true;
    let feed, finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) return new Promise((r) => { finish = r; });
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();

    // Merge PR on dock: Merging -> Started (not Merged).
    const mergeDock = $('#dock [data-act="merge-pr"]');
    assert.equal(mergeDock.hidden, false);
    mergeDock.click();
    mergeDock.click();
    assert.equal(mergeDock.textContent, 'Merging');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    assert.match(mergeDock.textContent, /Started/);

    // Switch to Needs for retry-land (Landing -> Queued to land, not Landed).
    $('.tab[data-tab=needs]').click();
    const landBtn = $('[data-act="retry-land"]');
    assert.ok(landBtn, 'retry-land button present');
    landBtn.click();
    landBtn.click();
    assert.equal(landBtn.textContent, 'Landing');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    assert.match(landBtn.textContent, /Queued to land/);
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 slice 3 E11): an off-tab refusal stayed active in ACT_FEEDBACK with no onClose dismissal
// and overwrote #notice on every refresh, wiping out later accepted results, Undo buttons, 2-click prompts, and project switches.
test('/pulse dismisses replaced or expired off-tab refusal notices so later results, Undo, and prompts stay visible', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = singleProjectActions();
    const timers = new Map();
    let tid = 1;
    w.setTimeout = (fn, ms) => { const id = tid++; timers.set(id, { fn, ms }); return id; };
    w.clearTimeout = (id) => { timers.delete(id); };
    let feed, finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) return new Promise((r) => { finish = r; });
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();

    // 1. Fail Pause on Actions, switch to Needs (refusal appears in #notice), then succeed with Hold (unblock).
    $('.tab[data-tab=actions]').click();
    const pauseBtn = $('[data-act="pause"][data-token*="sample"]');
    pauseBtn.click();
    finish({ ok: false, text: async () => 'host locked' });
    await settle();
    $('.tab[data-tab=needs]').click();
    assert.equal($('#notice').hidden, false);
    assert.match($('#notice').textContent, /host locked/);

    const holdBtn = $('[data-act="unblock"]');
    assert.ok(holdBtn, 'Hold (unblock) button present on Needs');
    holdBtn.click();
    finish({ ok: true, text: async () => 'ok' });
    await settle();
    assert.equal($('#notice').hidden, false);
    assert.match($('#notice').textContent, /unblock accepted/);
    assert.equal($('#notice button')?.textContent, 'Undo');
    // Force another redraw/refresh via snapshot to prove the old refusal does not come back.
    feed.emit('panel', { id: 'board', rev: 2, part: data.panels.board });
    await settle();
    assert.match($('#notice').textContent, /unblock accepted/);
    assert.equal($('#notice button')?.textContent, 'Undo');

    // 2. Fail Pause again, switch to Needs, arm 2-click Push button; prompt must survive refresh.
    $('.tab[data-tab=actions]').click();
    $('[data-act="pause"][data-token*="sample"]').click();
    finish({ ok: false, text: async () => 'still locked' });
    await settle();
    $('.tab[data-tab=needs]').click();
    assert.match($('#notice').textContent, /still locked/);
    const pushDock = $('#dock [data-act="push-now"]');
    pushDock.click();
    assert.match($('#notice').textContent, /Press again within 5 seconds/);
    feed.emit('panel', { id: 'board', rev: 3, part: data.panels.board });
    await settle();
    assert.match($('#notice').textContent, /Press again within 5 seconds/);

    // 3. Fail Pause again, switch to Needs, let the 10s hide timer expire; notice must stay hidden on refresh.
    $('.tab[data-tab=actions]').click();
    $('[data-act="pause"][data-token*="sample"]').click();
    finish({ ok: false, text: async () => 'locked again' });
    await settle();
    $('.tab[data-tab=needs]').click();
    assert.match($('#notice').textContent, /locked again/);
    for (const [id, t] of [...timers]) {
      if (t.ms === 10000) { timers.delete(id); t.fn(); }
    }
    assert.equal($('#notice').hidden, true);
    feed.emit('panel', { id: 'board', rev: 4, part: data.panels.board });
    await settle();
    assert.equal($('#notice').hidden, true);
  } finally {
    w.close();
  }
});

// Bug it catches (#4644 follow-up F7): switching view.repo while a dock request was in flight kept the old
// project's running state on the new project's button and catch() lacked current !== view?.repo, painting the
// old refusal and retry callback onto the new project's dock button.
test('/pulse clears dock feedback and ignores old refusal when view.repo changes mid-request', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = JSON.parse(read('../scripts/__tests__/units-actions.json'));
    data.panels.board.data.repo = 'alpha';
    const posts = [];
    let feed, finish;
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url, options) => {
      if (options) {
        posts.push(JSON.parse(options.body));
        return new Promise((r) => { finish = r; });
      }
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    for (const script of [...doc.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();

    const pauseDock = $('#pause');
    pauseDock.click();
    assert.equal(posts.at(-1)?.repo, 'alpha');
    assert.equal(pauseDock.classList.contains('is-run'), true);

    const beta = JSON.parse(JSON.stringify(data));
    beta.panels.board.data.repo = 'beta';
    feed.emit('panel', { id: 'board', rev: 2, part: beta.panels.board });
    await settle();
    assert.equal(pauseDock.classList.contains('is-run'), false, 'beta dock does not keep alpha Pausing state');
    assert.equal(pauseDock.textContent, '⏸ Pause');

    finish({ ok: false, status: 500, text: async () => 'alpha locked' });
    await settle();
    assert.equal(pauseDock.textContent, '⏸ Pause', 'alpha refusal does not paint Try again on beta dock');
    assert.doesNotMatch(pauseDock.nextElementSibling?.textContent || '', /alpha locked/);
    assert.equal($('#notice').hidden, true);
    pauseDock.click();
    assert.equal(posts.at(-1)?.repo, 'beta', 'clicking beta dock posts for beta, not alpha');
    finish({ ok: true, text: async () => 'ok' });
    await settle();
  } finally {
    w.close();
  }
});

// Bug it catches: Web Pulse hardcoded 5000 ms and 'Press again within 5 seconds' instead of reading DASH_SHARED.ARM_MS.
test('/pulse two-press confirmation uses DASH_SHARED.ARM_MS for prompt text and expiry timer', async () => {
  const w = pulseDom('https://example.com/pulse/');
  try {
    const doc = w.document, $ = (s) => doc.querySelector(s);
    const data = singleProjectActions();
    const timers = new Map();
    let tid = 1, feed;
    w.setTimeout = (fn, ms) => { const id = tid++; timers.set(id, { fn, ms }); return id; };
    w.clearTimeout = (id) => { timers.delete(id); };
    mockFeed(w, (s) => { feed = s; });
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    startPulse(w);
    w.DASH_SHARED = Object.freeze({ ...w.DASH_SHARED, ARM_MS: 3000 });
    feed.emit('snapshot', data);
    await settle();

    const pushDock = $('#dock [data-act="push-now"]');
    pushDock.click();
    assert.match($('#notice').textContent, /Press again within 3 seconds/);
    const armTimer = [...timers.values()].find((t) => t.ms === 3000);
    assert.ok(armTimer, 'confirmation expiry timer uses DASH_SHARED.ARM_MS');
    armTimer.fn();
    assert.equal($('#notice').hidden, true, 'notice hides when confirmation expires');
    assert.equal(pushDock.classList.contains('armed'), false, 'button disarms when confirmation expires');
  } finally {
    w.close();
  }
});

// Bugs it catches:
// - E11: Web Pulse left expired completed runs on screen until the body redrew.
// - E12: Web Pulse filtered remote-ci warnings out of the GitHub Actions band.
// - E20: Web Pulse hid "0 landed, not pushed" on a merge-only Push section.
test('/pulse Actions expires finished GitHub runs on tick, shows remote-ci warnings in band, and keeps landed count on merge-only Push', async () => {
  const w = pulseDom('https://example.com/pulse?tab=actions');
  try {
    const now = Date.parse('2027-01-01T12:00:00Z');
    let clock = now;
    const RealDate = w.Date;
    w.Date = class extends RealDate {
      constructor(...a) { super(...(a.length ? a : [clock])); }
      static now() { return clock; }
    };
    const data = singleProjectActions();
    const b = data.panels.board.data;
    b.unpushed = [];
    b.landingPr = { number: 418, url: 'https://github.com/example/app/pull/418', cards: 1 };
    b.remoteCi = {
      mode: 'on', state: 'red', sha: 'a3f9c21000000000000000000000000000000001',
      names: ['ci-gate'], checks: [{ name: 'ci-gate', state: 'red' }], reason: 'failed',
      url: 'https://github.com/example/app/actions/runs/1002', unpushed: 0,
    };
    b.githubJobs = [
      { key: 'card', purpose: 'card', kind: 'setup', state: 'done', runId: 'setup-1', endedAt: '2027-01-01T11:50:01Z', url: 'https://github.com/example/app/actions/runs/1003' },
      { key: 'probe', purpose: 'probe', kind: 'probe', state: 'failed', asOf: '2027-01-01T11:55:00Z', url: 'https://github.com/example/app/actions/runs/1004' },
    ];
    const relRec = data.panels.release?.data?.records?.[0];
    if (relRec) {
      relRec.suites = [{
        kind: 'release', version: '2.1.0', sha: 'a3f9c21000000000000000000000000000000001',
        since: '2027-01-01T11:55:00Z', ended: null, state: 'running',
        files: { done: 3, of: 5, failed: [] }, rerun: { round: 2, done: 1, total: 2 }, coverage: 'running', prep: { active: true },
        machine: { kind: 'actions', run: 5001, url: 'https://github.com/example/app/actions/runs/5001', machines: 4, done: 2, running: 2, failed: 0 },
      }];
    } else {
      data.panels.release = {
        data: {
          records: [{
            repo: b.repo,
            suites: [{
              kind: 'release', version: '2.1.0', sha: 'a3f9c21000000000000000000000000000000001',
              since: '2027-01-01T11:55:00Z', ended: null, state: 'running',
              files: { done: 3, of: 5, failed: [] }, rerun: { round: 2, done: 1, total: 2 }, coverage: 'running', prep: { active: true },
              machine: { kind: 'actions', run: 5001, url: 'https://github.com/example/app/actions/runs/5001', machines: 4, done: 2, running: 2, failed: 0 },
            }],
          }],
        },
      };
    }
    w.fetch = async (url) => {
      if (url === '/actions.json') return { ok: true, json: () => JSON.parse(read('actions.json')) };
      return { ok: true, json: () => ({}) };
    };
    startPulse(w);
    deliver(w, data);
    await settle();
    w.document.querySelector('[data-tab="actions"]').click();
    await settle();

    const text = w.document.querySelector('main').textContent;
    assert.match(text, /0 landed, not pushed/, 'merge-only Push section must keep landed count');
    assert.match(text, /GitHub Actions/);
    assert.match(text, /3 of 5 files.*rerun 2: 1 of 2.*coverage running.*prep concurrent/, 'Web Pulse suite row must show progress, rerun, coverage, and prep marker (E24)');
    assert.match(text, /Suite probe · failed \(as of 2027-01-01T11:55:00Z\)/, 'Web Pulse probe row must show its state (E26)');
    assert.equal(w.document.querySelectorAll('[data-gh-row]').length, 4, 'setup run, probe, suite, and remote-ci warning all appear');
    assert.match(w.document.querySelector('[data-gh-band]').textContent, /4 active/);

    // Advance 1s so setup-1 hits the 600s completion window; the 1s tick must remove it without redrawing.
    clock = now + 1000;
    const tick = w.intervals.find((i) => i.ms === 1000);
    assert.ok(tick, '1s interval registered');
    tick.fn();
    assert.equal(w.document.querySelectorAll('[data-gh-row]').length, 3, 'expired setup row removed on 1s tick');
    assert.match(w.document.querySelector('[data-gh-band]').textContent, /3 active/);
  } finally {
    w.close();
  }
});

// Bug caught (E2, E3, E4, E5, E8, E9): Actions band dropped prep title/workflow, future job progress/step, and
// saved card-check failure location; Worker Activity hid workflow beside job counts; Push drew Remote checks
// below facts; hidden-tab chrome refresh overwrote view before expiry check and mislabeled failure as active.
test('/pulse Board renders GitHub Actions details, Worker workflow, Push Remote checks first, and redraws on hidden expiry', async () => {
  const w = pulseDom('https://example.com/pulse');
  try {
    const now = Date.parse('2027-01-02T12:00:00Z');
    let clock = now;
    w.Date.now = () => clock;
    w.intervals = [];
    w.setInterval = (fn, ms) => w.intervals.push({ fn, ms });
    let hidden = false;
    Object.defineProperty(w.document, 'hidden', { get: () => hidden });
    const data = full();
    const b = data.panels.board.data;
    b.repoUrl = 'https://github.com/example/bookstore';
    b.remoteCi = {
      mode: 'on', state: 'red', sha: '90e3a12000000000000000000000000000000001',
      cards: 1, names: ['ci-gate'], checks: [{ name: 'ci-gate', state: 'red' }],
      url: 'https://github.com/example/bookstore/actions/runs/9095',
      repair: { enabled: true, maxFixes: 2, checks: { 'ci-gate': { status: 'open', card: 'c-fix', landedInRow: 0, needsYou: false, url: 'https://github.com/example/bookstore/actions/runs/9095', reason: '' } } },
    };
    b.unpushed = [{ card: 'c-u1', issue: 1, title: 'One', since: '2027-01-02T11:50:00Z' }];
    b.githubJobs = {
      jobs: [{
        id: 'future-1', kind: 'canary-matrix', workflow: '.github/workflows/canary.yml',
        sha: 'b4e8d12000000000000000000000000000000002', state: 'awaiting-quorum',
        url: 'https://github.com/example/bookstore/actions/runs/55',
        startedAt: '2027-01-02T11:58:00Z', endedAt: null,
        done: 2, of: 5, unit: 'shards', job: 'shard-3', jobStep: 'Verify', reason: 'waiting on shard 3',
      }],
      cardChecks: [
        { card: 'c-pass', issue: 10, result: 'pass', time: '2027-01-02T11:50:01Z', unresolved: false, workflow: 'ci.yml', runId: '701', url: 'https://github.com/example/bookstore/actions/runs/701' },
        { card: 'c-fail-stop', issue: 409, result: 'fail', time: '2027-01-02T11:40:00Z', unresolved: true, workflow: 'ci.yml', job: 'linux', jobStep: 'Run tests', runId: '702', url: 'https://github.com/example/bookstore/actions/runs/702' },
      ],
    };
    data.panels.belt.data.cards = [{
      repo: b.repo, card: 'c-412', issue: 412, title: 'Support retry headers', step: 'github',
      stepAt: '2027-01-02T11:58:00Z', pickedAt: '2027-01-02T11:55:00Z', start: '2027-01-02T11:55:00Z',
      usd: 1.2, track: { at: 3, since: '2027-01-02T11:58:00Z', steps: ['done', 'done', 'skipped', 'now', 'todo', 'todo'].map((state, i) => ({ name: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'][i], state })) },
      live: { github: { workflow: 'build.yml', commit: '7f2e3a1000000000000000000000000000000001', runId: '9110', url: 'https://github.com/example/bookstore/actions/runs/9110', startedAt: '2027-01-02T11:58:00Z', jobs: { done: 2, of: 4 } } },
    }];
    data.panels.release.data.records = [{
      repo: b.repo, url: b.repoUrl,
      suites: [{
        kind: 'release', step: 'release-prep', version: '1.71.0',
        sha: 'd91b20a000000000000000000000000000000001', since: '2027-01-02T11:55:00Z',
        ended: null, state: 'running',
        machine: { kind: 'actions', run: 9115, workflow: 'conveyor-suite.yml', url: 'https://github.com/example/bookstore/actions/runs/9115', machines: 12, done: 8, running: 3, failed: 1 },
      }],
    }];
    let feed;
    mockFeed(w, (s) => { feed = s; });
    for (const script of [...w.document.scripts]) w.eval(read(script.getAttribute('src').slice(1)));
    feed.emit('snapshot', data);
    await settle();

    const mainText = w.document.querySelector('main').textContent;
    assert.match(mainText, /Release-prep 1\.71\.0 · conveyor-suite\.yml/);
    assert.match(mainText, /2 of 5 shards/);
    assert.match(mainText, /Now: shard-3 · step Verify · waiting on shard 3/);
    assert.match(mainText, /Card #409 · ci\.yml/);
    assert.match(mainText, /linux stopped at "Run tests"/);
    assert.doesNotMatch(mainText, /A fix session has the log/);
    assert.match(mainText, /#412GitHub · build\.yml2\/4 jobs/);
    // F2: Worker Activity progress must not shrink below min-content (0px basis let .gha-link cover the job count at 390px).
    const style = w.document.createElement('style');
    style.textContent = read('units.css');
    w.document.head.append(style);
    const workerProg = w.document.querySelector('.row.gha-worker > .gha-prog');
    const workerLink = w.document.querySelector('.row.gha-worker > .gha-link');
    const workerAge = w.document.querySelector('.row.gha-worker > time');
    assert.ok(workerProg && workerLink && workerAge);
    const progCs = w.getComputedStyle(workerProg);
    assert.equal(progCs.flexGrow, '1');
    assert.equal(progCs.flexBasis, '160px');
    assert.equal(progCs.minWidth, 'min-content');
    assert.equal(w.getComputedStyle(workerLink).marginLeft, 'auto');
    assert.equal(w.getComputedStyle(workerAge).flexShrink, '0');
    assert.equal(w.getComputedStyle(workerAge).whiteSpace, 'nowrap');
    // Remote checks row must appear immediately after Push status row, before Push facts.
    const pushHead = w.document.querySelector('#push');
    const pushStatus = pushHead.nextElementSibling;
    assert.ok(pushStatus.nextElementSibling.classList.contains('ci-inline'), 'Remote checks must follow Push status directly');

    // E8: hide Board with 1 expiring pass + 1 failed card-check, receive chrome-only metrics update, and advance
    // clock inside UNITS.read() (after flush() starts) so a precheck before read() would miss expiry.
    const minData = full();
    minData.panels.board.data.remoteCi = { mode: 'off' };
    minData.panels.board.data.githubJobs = {
      jobs: [],
      cardChecks: [
        { card: 'c-pass', issue: 10, result: 'pass', time: '2027-01-02T11:50:01Z', unresolved: false, workflow: 'ci.yml', runId: '701', url: 'https://github.com/example/bookstore/actions/runs/701' },
        { card: 'c-fail-stop', issue: 409, result: 'fail', time: '2027-01-02T11:40:00Z', unresolved: true, workflow: 'ci.yml', job: 'linux', jobStep: 'Run tests', runId: '702', url: 'https://github.com/example/bookstore/actions/runs/702' },
      ],
    };
    minData.panels.belt.data.cards = [];
    minData.panels.release.data.records = [{ repo: b.repo, suites: [] }];
    feed.emit('snapshot', minData);
    await settle();
    assert.match(w.document.querySelector('[data-gh-band]').textContent, /1 failed · 1 recent/);

    const origRead = w.UNITS.read;
    let jumpOnRead = true;
    w.UNITS.read = (...args) => {
      if (jumpOnRead) {
        jumpOnRead = false;
        clock = now + 2000;
        return origRead(args[0], args[1], args[2], clock);
      }
      return origRead(...args);
    };
    hidden = true;
    minData.panels.metrics.data.records[0].rates = { h24: { cardsPerHour: 1.5, usdPerHour: 4.0 } };
    feed.emit('panel', { id: 'metrics', rev: 2, part: minData.panels.metrics });
    hidden = false;
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    w.UNITS.read = origRead;
    assert.equal(w.document.querySelectorAll('[data-gh-row]').length, 1);
    assert.match(w.document.querySelector('[data-gh-band]').textContent, /1 failed/);
  } finally {
    w.close();
  }
});

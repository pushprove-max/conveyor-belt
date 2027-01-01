// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { compare, inert, items, load } from '../mockup-diff.mjs';
import { cases, contrast, cssBlock, cssVars, frames, full, settle, tick } from './dashboard-view.helpers.mjs';
import { live, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const btn = (root, label) => [...root.querySelectorAll('button')].find((b) => b.textContent === label);
// A blocked card's row, and a press of an action in its fold More that asks for a second click.
const blockedRow = (w, issue) => [...w.document.querySelectorAll('[data-group="blocked"] .rows > li')].find((li) => li.querySelector('.issue').textContent === `#${issue}`);
const twice = async (b) => { b.click(); b.click(); await settle(); };

test('Every Needs you kind offers an action and Retry the fix targets the blocked fix alone', async () => {
  const d = full(), data = d.panels.needs.data, { cards, entries } = data;
  const [base] = cards.blocked, { repo, since } = base;
  const id = 'c20261219T090000-sample-0';
  cards.blocked.push({ repo, since, issue: 0, name: 'Push', card: id, push: true, fix: { card: id, state: 'blocked' },
    title: '2 test files failed, and the fix is blocked', failedChecks: ['a.test', 'b.test'], reason: 'Build stopped',
    excerpt: '== a.test\nFAIL first\nFAIL last\n== b.test\nERROR second', unpushed: [{ issue: 1 }], landed: 2, landedAt: 'abc', timedOut: false });
  cards.asks = [{ ...base, card: 'c3-17', question: 'Which format?', options: ['CSV', 'PDF'] }];
  cards.before = [{ ...base, section: 'A change' }];
  cards.pipeline = [base];
  cards.farDeps = [{ ...base, ref: 'other#1', line: 'Depends on: other#1' }];
  data.tests = [base];
  data.engines = [{ ...base, commit: 'abcd123' }];
  data.testRules = [{ ...base, time: since, matched: 4, cap: 3 }];
  data.prices = [{ models: ['sample'] }];
  data.unserved = [{ repo, kind: 'feature', count: 1 }];
  for (const kind of ['stopped', 'nightly', 'whole', 'pick']) entries[kind] = [base];
  entries.remoteCi = [{ ...base, reason: 'Failed run: https://github.com/o/r/actions/runs/1', url: 'https://github.com/o/r/actions/runs/1' }];
  entries.heldCards = [{ ...base, issue: 0, card: 'c3-0', label: 'Held' }];
  entries.shutDeps = [{ ...base, dependency: 9 }];
  entries.covered = [{ ...base, sha: 'a'.repeat(40), priority: 'P2' }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const row = kind => $(w, `.needs-deck-canvas [data-group="${kind}"] .rows > li`);
  for (const kind of [...data.kinds.map(k => k.kind), 'decisions', 'pushes']) {
    // A remote check's row has no button: its action is the link of the failed run.
    assert.ok(row(kind)?.querySelector(kind === 'remoteCi' ? '.reason a[href$="/actions/runs/1"]' : 'button:not(:disabled)'), kind + ' ' + $(w, '.needs-deck-canvas .state-detail')?.outerHTML);
  }
  const push = row('pushes');
  assert.match(push.textContent, /a\.test.*FAIL last.*b\.test.*ERROR second/);
  assert.match(push.textContent, /Build stopped/);
  const actions = [...push.querySelectorAll('.act-row button')];
  assert.deepEqual(actions.map(b => b.textContent), ['Retry the fix', 'Start the fix over', 'Ask the Foreman', 'Push anyway']);
  actions[0].click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { repo, action: 'retry', args: [id] } }]);
  // Bug it catches: Push anyway pushed past the failed tests on one click, or did not name them and every landing.
  cards.blocked[1] = { ...cards.blocked[1], card: id.replace('T09', 'T08'), fix: { card: id.replace('T09', 'T08'), state: 'blocked' } };
  w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  const anyway = [...row('pushes').querySelectorAll('.act-row button')].find(b => b.textContent === 'Push anyway');
  anyway.click();
  await settle();
  assert.equal(anyway.textContent, 'Click again: push 2 landed commits with no tests. Failed tests: a.test, b.test.');
  assert.equal(w.posts.length, 1, 'the first click pushes nothing');
  anyway.click();
  await settle();
  assert.deepEqual(w.posts.slice(1), [{ url: 'control', body: { repo, action: 'push-anyway', args: ['abc'] } }]);
  for (const [index, action, flags] of [[1, 'retry', ['--fresh']], [2, 'ask-push', []]]) {
    const card = 'c20261219T09000' + index + '-sample-0';
    cards.blocked[1] = { ...cards.blocked[1], card, fix: { card, state: 'blocked' } };
    w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
    // The focused Push row displayed shortcuts that did nothing.
    row('pushes').focus();
    key(w, index === 1 ? 'f' : 'a', w.document.activeElement);
    await settle();
    assert.deepEqual(w.posts.at(-1), { url: 'control', body: { repo, action, args: [card, ...flags] } });
  }
  assert.match(row('pushes').textContent, /With the Foreman since/);
  assert.ok(row('pushes').classList.contains('is-foreman'));
  assert.equal(w.DASH_APP.stoppedOf(data).some(x => x.push), false);
  key(w, 'r', row('pushes'));
  await settle();
  assert.deepEqual(w.posts.at(-1).body, { repo, action: 'retry', args: [cards.blocked[1].card] });
  // A work note moves the push row into Foreman has it (matching /pulse) and out of Needs you counts.
  cards.blocked[1].foreman = { note: 'Checking', since: new Date().toISOString(), ask: false };
  w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  assert.equal(row('pushes'), null, 'Foreman-owned push leaves Push failures');
  assert.match(row('foremanHas').textContent, /Foreman: Checking/);
  // Bug it catches (#4512 E8): Foreman-owned push row keeps its waiting-landings count chip.
  assert.match(row('foremanHas').textContent, /1 landing waits/);
  // Bug it catches (#4512 E4): Foreman-owned push row keeps its failed-file summary inside Why it blocked.
  const fmMore = row('foremanHas').querySelector(':scope > details.block-more');
  assert.match(fmMore.textContent, /a\.test.*FAIL last.*b\.test.*ERROR second/);
  // Bug it catches (#4512 E6): Foreman-owned push row keeps non-Recommended owner actions and keyboard shortcuts.
  assert.equal(row('foremanHas').querySelector('.rec-btn'), null, 'Foreman-owned push has no Recommended button');
  assert.deepEqual([...row('foremanHas').querySelectorAll('.act-row button')].map((b) => b.textContent),
    ['✓ Retried', 'Start the fix over', '✓ Asked', 'Push anyway']);
  const postsBefore = w.posts.length;
  row('foremanHas').focus();
  key(w, 'r', w.document.activeElement);
  await settle();
  assert.equal(w.posts.length, postsBefore, 'pressing R does not repeat a retry that already succeeded');
  key(w, 'f', w.document.activeElement);
  await settle();
  assert.equal(w.posts.length, postsBefore + 1, 'pressing F in Foreman has it sends a new request');
  assert.deepEqual(w.posts.at(-1).body, { repo, action: 'retry', args: [cards.blocked[1].card, '--fresh'] });
  assert.equal(w.DASH_APP.stoppedOf(data).some(x => x.push), false);
  cards.blocked[1].foreman = { note: 'Retry?', since: new Date().toISOString(), ask: true };
  w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  assert.equal(row('pushes').classList.contains('is-foreman'), false);
  assert.ok(w.DASH_APP.stoppedOf(data).some(x => x.push));
});

// Bugs it catches: Needs you gave no Push anyway while a push ran; a push that runs counted as an item that waits for the
// owner; the row stayed once git push sent the commits; or a refresh took the focus or the first click away.
test('Needs you: a push that runs has a row with Push anyway, and is in no count', async () => {
  const d = full(), data = d.panels.needs.data, repo = data.cards.blocked[0].repo;
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), before = w.DASH_APP.needsCount(data);
  const send = (stage, card = 'push 7.1') => {
    data.cards.pushRuns = [{ repo, card, issue: 0, name: 'Push', since: d.updatedAt, landed: 2, unpushed: [{ sha: 'aaa' }, { sha: 'bbb' }], pushing: { stage, by: 'loop', files: null } }];
    w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  };
  const button = () => $(w, '.needs-deck-canvas [data-group="pushRuns"] .rows > li .act-row button');
  send('tests');
  assert.match(button().closest('li').textContent, /Push of 2 landed commits in progress/);
  assert.equal(w.DASH_APP.needsCount(data), before);
  button().focus();
  button().click();
  send('hook');
  assert.equal(button().textContent, 'Click again: push 2 landed commits with no tests. The tests did not end.');
  assert.equal(w.document.activeElement, button());
  assert.equal(w.posts.length, 0, 'the first click pushes nothing');
  button().click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { repo, action: 'push-anyway', args: ['bbb'] } }]);
  send('pushed');
  assert.equal(button(), null);
  send('tests', 'push 8.1');
  assert.equal(button().textContent, 'Push anyway', 'the next push does not keep the note of the one before it');
});

// Bugs it catches: a card landed, or another test failed, between the two clicks on Push anyway, and the second click
// pushed it though the button still gave the old count or files; or a failed push whose fix card builds had no row.
test('Needs you: a redraw with another count or other failed files takes the first click on Push anyway back', async () => {
  const d = full(), data = d.panels.needs.data, repo = data.cards.blocked[0].repo, error = { sha: 'abc', kind: 'check', failedChecks: ['a.test.sh'] };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const send = (group, landed, files) => {
    const push = { repo, issue: 0, name: 'Push', since: d.updatedAt, landed };
    data.cards.blocked = group === 'pushes' ? [{ ...push, card: 'push', push: true, title: 'Push failed', reason: 'x', failedChecks: files, timedOut: false, unpushed: [], landedAt: 'bbb' }] : [];
    data.cards.pushRuns = group === 'pushes' ? [] : [{ ...push, card: 'push 1', unpushed: Array(landed).fill({ sha: 'bbb' }), last: { ok: false, started: true, sha: 'abc' }, error: { ...error, failedChecks: files } }];
    w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  };
  for (const group of ['pushRuns', 'pushes']) {
    const button = () => [...w.document.querySelectorAll(`.needs-deck-canvas [data-group="${group}"] .act-row button`)].find((b) => /Push anyway|Click again/.test(b.textContent));
    send(group, 1, ['a.test.sh']);
    for (const [landed, files, said] of [[2, ['a.test.sh'], 'push 2 landed commits with no tests. Failed tests: a.test.sh.'],
      [2, ['a.test.sh', 'b.test.sh'], 'push 2 landed commits with no tests. Failed tests: a.test.sh, b.test.sh.']]) {
      button().click();
      assert.match(button().textContent, /^Click again/, group);
      send(group, landed, files);
      assert.equal(button().textContent, 'Push anyway', group);
      button().click();
      await settle();
      assert.equal(button().textContent, `Click again: ${said}`, group);
      assert.equal(w.posts.length, 0, group);
      send(group, landed + 1, files);
    }
  }
});

// Bug it catches: with the fix of a failed push blocked and the full suite of Push landed under way, the failed row's
// Push anyway named the failed test of the push before and did not say that the tests of this one did not end.
test('Needs you: Push anyway on a failed push says what the suite under way found, as the row of that suite does', async () => {
  const d = full(), data = d.panels.needs.data, repo = data.cards.blocked[0].repo, card = 'c20261219T090000-sample-0';
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const send = (failed) => {
    const push = { repo, issue: 0, name: 'Push', since: d.updatedAt, landed: 2 };
    data.cards.blocked = [{ ...push, card, push: true, fix: { card, state: 'blocked' }, title: '1 test file failed, and the fix is blocked', reason: 'x',
      failedChecks: ['old.test.sh'], timedOut: false, unpushed: [], landedAt: 'bbb' }];
    data.cards.pushRuns = failed ? [{ ...push, card: 'push 1', unpushed: [{ sha: 'aaa' }, { sha: 'bbb' }], fullTest: { command: true, running: { how: 'push', counts: { files: { failed } } }, last: null } }] : [];
    w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  };
  const button = (group) => [...w.document.querySelectorAll(`.needs-deck-canvas [data-group="${group}"] .act-row button`)].find((b) => /Push anyway|Click again/.test(b.textContent));
  send(null);
  button('pushes').click();
  assert.equal(button('pushes').textContent, 'Click again: push 2 landed commits with no tests. Failed tests: old.test.sh.');
  for (const [failed, said] of [[[], 'The tests did not end.'], [['new.test.sh'], 'Failed tests: new.test.sh. The tests did not end.']]) {
    send(failed);
    for (const group of ['pushes', 'pushRuns']) {
      assert.equal(button(group).textContent, 'Push anyway', `${group}: the first click was for other words`);
      button(group).click();
      assert.equal(button(group).textContent, `Click again: push 2 landed commits with no tests. ${said}`, group);
    }
  }
  assert.equal(w.posts.length, 0);
});

test('A refused retry shows the reason without exposing the origin guard’s HTML page', async () => {
  const d = full(), card = d.panels.needs.data.cards.blocked[0];
  for (const [status, type, text, shown] of [
    [400, 'text/plain', 'Check the action and its arguments.', 'Check the action and its arguments.'],
    [403, 'text/html', '<h1>Forbidden</h1>', 'The server refused the request (HTTP 403).'],
  ]) {
    const w = live({ query: '?tab=overview', open: ['needs'] }, d), retry = btn(blockedRow(w, card.issue), 'Retry');
    w.reply = new Response(text, { status, headers: { 'Content-Type': `${type}; charset=utf-8` } });
    await twice(retry);
    assert.equal(retry.closest('.answer').querySelector('.af-why').textContent, `Not done: ${shown}`);
  }
});

test('Triage sends the clicked action for its own card and question, then marks only that row handled', async () => {
  const d = full(), { cards, decisions } = d.panels.needs.data;
  const bump = 'Bump to $30 & retry kept · ~$2 to land';
  const options = ['Per-IP + route (60/min)', 'Global pool (300/min)'];
  const since = '2026-11-09T10:00:00Z';
  cards.blocked = [13, 14, 15, 20].map((issue) => ({
    ...cards.blocked[0], issue, card: `c2-${issue}`,
    triage: { diag: 'Reached the `USD` cap.', recommended: { label: bump, action: 'retry', args: [issue, '--usd', 30] } },
  }));
  cards.asks = [16, 17, 18, 22, 21].map((issue) => ({
    repo: 'sample', issue, card: `c3-${issue}`, question: 'Which rate limit?', options, since,
    triage: {
      diag: 'Choose a limit.', ruling: { question: 'Limit by route?', answer: 'Yes' },
      recommended: { label: `Option 1: ${options[0]} · Isolates noisy IPs`, action: 'decide', args: [`c3-${issue}`, 1] },
      alternatives: [
        { label: `Option 2: ${options[1]}`, action: 'decide', args: [`c3-${issue}`, 2] },
        { label: 'Shut card', action: 'shut', args: [`c3-${issue}`] },
      ],
    },
  }));
  decisions[0].triage = { diag: 'Choose a release.', recommended: { label: 'Answer', action: 'answer', args: [decisions[0].id] } };
  decisions[0].triage.alwaysRule = { kind: 'first-test-retry' };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const deck = $(w, '.needs-deck-canvas');
  assert.match(deck.querySelector('[data-group="asks"] .precedent').textContent, /Limit by route\? · Yes/);
  const decision = deck.querySelector('[data-group="decisions"]');
  assert.equal(decision.querySelector('.diag-strip').textContent, 'Choose a release.');
  decision.querySelector('.rec-btn').click();
  assert.equal(w.document.activeElement, decision.querySelector('.field'));
  // Reload must show the restored draft without another click on Custom.
  const input = decision.querySelector('.field');
  input.value = 'Still checking';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  const reload = live({ query: '?tab=overview', open: ['needs'], session: w.sessionStorage }, d);
  const restored = $(reload, '[data-group="decisions"] .custom-wrap');
  assert.equal(restored.querySelector('input').value, input.value);
  assert.equal(restored.hidden, false);
  async function click(group, index, label, action, args) {
    const row = deck.querySelectorAll(`[data-group="${group}"] .triage`)[index];
    const button = [...row.querySelectorAll(index ? '.alt-btn' : '.rec-btn')]
      .find((b) => b.textContent === (index ? label : `Recommended ${label}`));
    assert.ok(button, label);
    assert.doesNotMatch(row.textContent, /Handled/);
    button.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: 'sample', action, args } }]);
    assert.ok(button.classList.contains('is-ok'), label);
    assert.match(button.textContent, /^✓ /);
  }
  // A blocked card's own actions are in its fold More: the higher cap its triage offers, and Hold with one click.
  async function act(issue, label, action, args, clicks) {
    const b = btn(blockedRow(w, issue).querySelector('.fm-more'), label);
    for (let i = 0; i < clicks; i += 1) { assert.equal(w.posts.length, 0, label); b.click(); }
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: 'sample', action, args } }]);
  }
  await act(13, bump, 'retry', ['13', '--usd', '30'], 2);
  await act(14, 'Retry fresh', 'retry', ['14', '--fresh'], 2);
  await act(15, 'Hold', 'unblock', ['15'], 1);
  await click('asks', 0, 'Option 1: Per-IP + route (60/min) · Isolates noisy IPs', 'decide', ['c3-16', '1', '--asked', since]);
  await click('asks', 1, 'Option 2: Global pool (300/min)', 'decide', ['c3-17', '2', '--asked', since]);
  await click('asks', 2, 'Shut card', 'shut', ['c3-18']);
  // Custom must send the typed text to the right endpoint, never the recommended option.
  async function custom(group, text, expected, index = -1) {
    const row = [...deck.querySelectorAll(`[data-group="${group}"] .triage`)].at(index);
    const toggle = [...row.querySelectorAll('button')].find((b) => b.textContent === 'Custom…');
    const wrap = row.querySelector('.custom-wrap');
    if (group === 'decisions') toggle.click(); // Recommended already opened the answer field.
    assert.equal(wrap.hidden, true);
    toggle.click();
    assert.equal(wrap.hidden, false);
    const field = wrap.querySelector('input');
    assert.equal(field.placeholder, 'Type custom instruction, scope comment, or decision answer...');
    assert.equal(field.maxLength, 500);
    field.value = text;
    field.dispatchEvent(new w.Event('input', { bubbles: true }));
    const run = wrap.querySelector('.btn-primary');
    assert.equal(run.textContent, 'Run');
    run.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [expected]);
    assert.ok(run.classList.contains('is-ok'), group);
    assert.match(run.textContent, /^✓ /);
    if (group !== 'blocked') assert.equal(row.querySelector('.rec-btn').disabled, true);
  }
  await custom('blocked', 'Only fix tests', { url: 'control', body: { repo: 'sample', action: 'comment-retry', args: ['20', 'Only fix tests'] } });
  await custom('asks', 'Per user', { url: 'control', body: { repo: 'sample', action: 'decide', args: ['c3-21', 'Per user'] } });
  // The server refuses a typed option number without the question time.
  await custom('asks', '2', { url: 'control', body: { repo: 'sample', action: 'decide', args: ['c3-22', '2', '--asked', since] } }, -2);
  const { id, askedAt, repo } = decisions[0];
  // A disabled save button must not block the decision answer.
  const save = decision.querySelector('.save-rule');
  save.click();
  await settle();
  assert.ok(save.disabled);
  w.posts.splice(0);
  await custom('decisions', 'Ship tomorrow', { url: 'answer', body: { id, askedAt, repo, answer: 'Ship tomorrow' } });
  // A slice without an issue can retry by card, but cannot post a custom comment.
  cards.blocked.push({ ...cards.blocked[0], card: 'c4-0', issue: 0,
    triage: { recommended: { action: 'retry', label: 'Retry', args: ['c4-0'] } } });
  cards.blocked.shift(); // Keep both new cards on the first page of five.
  cards.blocked.push({ ...cards.blocked[0], card: 'c4-19', issue: 19,
    triage: { safe: true, diag: 'Tests failed.', recommended: { action: 'retry', label: 'Retry', args: [19] } } });
  w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  const slice = [...deck.querySelectorAll('[data-group="blocked"] .rows > li')].at(-2);
  assert.doesNotMatch(slice.textContent, /Custom…/);
  assert.equal(slice.querySelector('.custom-wrap'), null);
  await twice(btn(slice, 'Retry'));
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: 'sample', action: 'retry', args: ['c4-0'] } }]);
  // A refusal must leave the other choices available without a false Handled badge.
  w.replies = { control: { ok: false, status: 409, text: async () => 'Already queued' } };
  const last = blockedRow(w, 19), retry = btn(last, 'Retry');
  await twice(retry);
  assert.equal(retry.disabled, false);
  assert.equal(btn(last, 'Stop this card').disabled, false);
  assert.equal(retry.closest('.answer').querySelector('.af-why').textContent, 'Not done: Already queued');
  assert.equal(deck.querySelector('.batch-bar').hidden, false);
});

test('Saving a standing rule emits open-drawer without handling the card or leaving stale diagnostics after SSE', async () => {
  const d = full(), part = d.panels.needs, card = part.data.cards.blocked[0];
  card.tail = 'step two failed';
  card.triage = {
    safe: true, diag: 'Tests failed.', alwaysRule: { kind: 'first-test-retry' },
    recommended: { action: 'comment-retry', args: [card.issue, card.tail], label: 'Retry', why: 'Check `step two`.' },
  };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const row = () => $(w, '.needs-deck-canvas [data-group="blocked"] .triage').closest('li');
  const save = [...row().querySelectorAll('button')].find((b) => b.textContent === 'Always do this');
  let trigger;
  w.addEventListener('open-drawer', (e) => { trigger = e.target; }, { once: true });
  save.click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { repo: card.repo, action: 'standing', args: ['first-test-retry', 'on'] } }]);
  assert.equal(trigger, save);
  const retry = btn(row(), 'Retry');
  assert.equal(retry.disabled, false);
  // A refused retry must not allow a second POST for the saved rule.
  w.replies = { control: { ok: false, status: 409, text: async () => 'Already queued' } };
  await twice(retry);
  assert.match(row().querySelector('.af-why').textContent, /Already queued/);
  assert.ok(save.disabled);
  const more = row().querySelector('.block-more'), summary = more.querySelector('summary');
  assert.equal(summary.textContent, 'Why it blocked');
  summary.click();
  assert.ok(more.open);
  assert.match(more.querySelector('.output').textContent, /step two failed/);
  summary.click();
  assert.equal(more.open, false);
  card.triage.alwaysRule = null;
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  assert.doesNotMatch(row().textContent, /Always do this/);
});

test('Run 3 Safe Recommended skips guarded and unsafe cards and hides the bar after sending', async () => {
  const d = full(), part = d.panels.needs, cards = part.data.cards.blocked;
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const bar = $(w, '.needs-deck-canvas .batch-bar');
  assert.ok(bar.hidden, 'no triage in the snapshot');
  const add = (issue, action, args, flags = {}) => cards.push({
    ...cards[0], issue, card: `c3-${issue}`, push: action === 'push-now',
    triage: { safe: true, recommended: { action, args }, ...flags },
  });
  add(19, 'comment-retry', [19, 'First failure']);
  add(14, 'shut', ['c3-14']);
  add(15, 'retry', [15], { guardrail: 'Security check' });
  add(16, 'comment-retry', [16, 'Tests failed']);
  add(17, 'retry', [17], { safe: false });
  add(18, 'push-now', []);
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  const run = $(w, '#btn-run-safe');
  assert.equal(bar.hidden, false);
  // Running the batch must not post a second issue comment for a handled row.
  await twice(btn(blockedRow(w, 19), 'Retry'));
  assert.equal(run.textContent, 'Run 3 Safe Recommended');
  run.click();
  await settle();
  // The row must not repeat a retry already sent by the batch either.
  const sent = btn(blockedRow(w, 16), 'Retry');
  await twice(sent);
  assert.equal(sent.closest('.answer').querySelector('.af-why').textContent, 'Not done: Already sent');
  assert.deepEqual(w.posts, [
    { url: 'control', body: { repo: 'sample', action: 'retry', args: ['19'] } },
    { url: 'control', body: { repo: 'sample', action: 'shut', args: ['c3-14'] } },
    { url: 'control', body: { repo: 'sample', action: 'comment-retry', args: ['16', 'Tests failed'] } },
    { url: 'control', body: { repo: 'sample', action: 'push-now', args: [] } },
  ]);
  assert.ok(bar.hidden);
});

test('Push and Dependencies keep light-theme links and focus visible on the card and its reason', () => {
  // jsdom cannot resolve the inherited theme variables in the nested dock rules.
  const light = cssVars(cssBlock(':root {'));
  const card = { ...light, ...cssVars(cssBlock('.needs-deck-canvas .ops-item {')) };
  for (const ground of ['surface', 'surface-2']) {
    assert.ok(contrast(card.accent, card[ground]) >= 4.5, `link on ${ground}`);
    assert.ok(contrast(card.focus, card[ground]) >= 3, `focus on ${ground}`);
  }
  assert.match(cssBlock('& .dock-body {'), /background: var\(--bg\)/);
});

test('Needs you does not promise a batch retry on a new commit while another fix is open', () => {
  const d = full(), card = d.panels.needs.data.cards.blocked[0];
  Object.assign(card, { push: true, check: 'lib/cart.test.js' });
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const hint = $(w, '[data-group="pushes"] .retry-does').textContent;
  assert.match(hint, /lib\/cart\.test\.js.*each fix card to close or land.*blocked card.*later landing changes a failed test file or a file linked to it/);
  assert.match(hint, /main must also move/i);
});

test('Ops targets the row’s project and waits for removal before releasing or marking the issue handled', async () => {
  const d = full(), { cards, entries } = d.panels.needs.data;
  const repo = 'bookshop';
  cards.blocked = [416, 417].map((number) => ({
    repo, card: `c3-${number}`, push: true, landingPr: { number },
    unpushed: [1, 2, 3].map((issue) => ({ issue })),
    triage: { diag: 'Main has changes to push.', recommended: { action: 'push-now', args: [] }, alwaysRule: { kind: 'push-retry' } },
  }));
  entries.shutDeps = [409, 410].map((dependency) => ({
    repo, issue: 422, dependency, direct: dependency === 409, card: `c1-${dependency}`, title: 'Export audit CSV',
  }));
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const rows = (group) => w.document.querySelectorAll(`.needs-deck-canvas [data-group="${group}"] .ops-item`);
  const [merge, push] = rows('pushes'), [remove, close] = rows('shutDeps');
  assert.doesNotMatch(close.textContent, /Remove dep/, 'a follow-up cannot be removed from Depends on');
  const click = async (row, label) => {
    const b = [...row.querySelectorAll('button')].find((el) => el.textContent === label);
    assert.ok(b && !b.disabled, label);
    b.click();
    await settle();
    return b;
  };
  const post = (action, ...args) => ({ url: 'control', body: { repo, action, args } });
  let trigger;
  w.addEventListener('open-drawer', (e) => { trigger = e.target; }, { once: true });
  const save = await click(push, 'Always do this');
  assert.equal(trigger, save);
  assert.match(push.textContent, /✓ Saved/);
  assert.doesNotMatch(push.textContent, /✓ Started/);
  await click(push, 'Push now · Pushes 3 commits');
  assert.match(push.textContent, /✓ Started/);
  await click(merge, 'Merge PR #416');
  assert.match(merge.textContent, /✓ Started/);
  await click(close, 'Close #422');
  assert.match(close.textContent, /✓ Closed/);
  assert.deepEqual(w.posts.splice(0), [
    post('standing', 'push-retry', 'on'), post('push-now'), post('merge-pr', '416'), post('close', '422'),
  ]);
  const label = 'Remove dep #409 & release', depends = post('depends', '422', 'remove', '409');
  w.reply = { ok: false, status: 409, text: async () => 'Issue changed' };
  await click(remove, label);
  assert.deepEqual(w.posts.splice(0), [depends]);
  assert.match(remove.textContent, /Issue changed/);
  let accept;
  w.reply = new Promise((resolve) => { accept = resolve; });
  await click(remove, 'Try again');
  assert.deepEqual(w.posts, [depends]);
  assert.doesNotMatch(remove.textContent, /✓ Removed/);
  delete w.reply;
  accept({ ok: true, status: 200, text: async () => 'Removed' });
  await settle();
  assert.deepEqual(w.posts, [depends, post('release', '422')]);
  assert.match(remove.textContent, /✓ Removed/);
});

test('Already done shows the evidence and sends the commit only for Close as done', async () => {
  const d = full(), data = d.panels.needs.data, repo = 'sample', sha = 'ab12345678';
  const repoUrl = 'https://example.com/org/sample', reason = 'Already done by #12: same fix';
  data.entries.covered = [{ issue: 5 }, { card: 'c20261210T182707-r-0' }].map((x) => ({
    ...x, repo, repoUrl, sha, reason, priority: 'P2', title: 'Fix copy',
  }));
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const group = $(w, '[data-group="covered"]');
  assert.equal(group.querySelector('h3').textContent, 'Already done');
  const rows = group.querySelectorAll('li.row');
  assert.equal(rows.length, 2);
  for (const [i, id] of ['5', data.entries.covered[1].card].entries()) {
    const row = rows[i];
    assert.ok(row.querySelector('.hint').textContent.includes(reason));
    assert.equal(row.querySelector('.hint a').href, `${repoUrl}/commit/${sha}`);
    const buttons = [...row.querySelectorAll('.answer button')];
    assert.deepEqual(buttons.map(b => b.textContent), ['Build it anyway', 'Close as done']);
    buttons[i].click();
    await settle();
    const body = i ? { repo, action: 'close', args: [id, sha] } : { repo, action: 'release', args: [id] };
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body }]);
  }
});

test('Held cards without issues raise the badge and each button targets its own card', async () => {
  const d = full(), data = d.panels.needs.data, repo = 'sample';
  data.cards = { waiting: [], blocked: [] };
  data.entries.heldCards = ['c20261210T182707-r-0', 'c20261210T182708-r-0'].map((card) => ({
    repo, card, title: 'Fix `copy`', label: 'Review follow-up of #7', reason: 'Held for approval',
  }));
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  assert.equal($(w, '#pill-needs').getAttribute('aria-label'), 'Needs you: 2');
  // Held cards lost their heading under Held Intake because it belonged to Ops & Deps.
  $(w, '[data-dock-filter="held"]').click();
  assert.ok($(w, '[data-dock-sec="heldCards"]:not([hidden], [data-dock-off])'));
  const rows = w.document.querySelectorAll('.needs-deck-canvas [data-group="heldCards"] .ops-item');
  assert.equal(rows.length, 2);
  for (const [i, label] of ['Release', 'Shut'].entries()) {
    const { card } = data.entries.heldCards[i];
    assert.match(rows[i].textContent, /Fix copy.*Review follow-up of #7.*Held for approval/);
    const button = [...rows[i].querySelectorAll('button')].find((b) => b.textContent === label);
    button.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo, action: label.toLowerCase(), args: [card] } }]);
  }
});

test('Held Intake sends the selected issue and never marks a sibling handled', async () => {
  const d = full(), repo = 'bookshop';
  d.panels.needs.data.cards.pipeline = [424, 425, 426, 427].map((issue) => ({
    repo, issue, title: 'Repeated block', cost: 'One check', triage: { diag: 'Repeated block', guardrail: 'Pipeline' },
  }));
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const rows = [...w.document.querySelectorAll('.needs-deck-canvas [data-group="pipeline"] .ops-item')];
  assert.equal(rows.length, 4);
  assert.match(rows[0].textContent, /Cost to every card: One check/);
  const handled = new Set();
  for (const [index, label, action, issue] of [
    [2, 'Close as stale noise', 'close', '426'],
    [1, 'Release #425', 'release', '425'],
    [0, 'Keep held', 'hold', '424'],
  ]) {
    const button = [...rows[index].querySelectorAll('button')].find((b) => b.textContent === label);
    assert.ok(button && !button.disabled, label);
    button.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo, action, args: [issue] } }]);
    handled.add(index);
    rows.forEach((row, i) => assert.equal(Boolean(row.querySelector('.is-ok')), handled.has(i), label));
  }
});

test('Ops replaces the shut hint, sends exact controls and keeps only the dismissed review hidden across SSE', async () => {
  const d = full(), part = d.panels.needs, data = part.data;
  const [card] = data.cards.blocked, { repo, issue, url, since } = card;
  // An unnamed land-branch card must show its id instead of the generic "branch" label.
  card.issue = 0;
  delete card.name;
  delete card.url;
  card.onMain = true;
  card.triage = { diag: 'Already on main', recommended: { action: 'shut', label: 'Shut', args: [card.card] } };
  data.kinds = [...data.kinds, { kind: 'future', title: 'Future' }];
  data.entries = {
    stopped: [{ repo, title: 'Stopped', reason: 'Signal received' }],
    nightly: [{ repo, title: 'Nightly off' }],
    whole: [{ repo, issue, url, since, title: 'Review failed' }],
    future: [{ repo, title: 'Unknown alert', reason: 'Read only' }],
  };
  const w = live({ open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const row = (kind) => deck.querySelector(`[data-group="${kind}"] .rows > li`);
  assert.doesNotMatch(deck.textContent, /conveyor\.sh shut/);
  assert.equal(row('blocked').querySelector('.item-title .issue').textContent, `card ${card.card}`);
  for (const [kind, label, action, args] of [
    ['blocked', 'Shut card', 'shut', [card.card]],
    ['stopped', 'Resume loop', 'resume', []],
    ['nightly', 'Enable nightly', 'rules', ['nightly=on']],
  ]) {
    const b = row(kind).querySelector('.act-row button');
    assert.equal(b.textContent, label);
    b.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo, action, args } }]);
  }
  assert.equal(row('future').querySelector('.title').textContent, 'Unknown alert');
  assert.equal(row('future').querySelector('button'), null);
  assert.equal(row('whole').querySelector('a.issue').href, url);
  assert.deepEqual(Array.from(row('whole').querySelectorAll('button'), b => b.textContent), ['Dismiss']);
  // Issue 3858, D3. Bug it catches: Dismiss on REVIEW FAILED only updated an in-memory Set and sent no control action.
  row('whole').querySelector('button').click();
  assert.equal(row('whole').hidden, true);
  assert.equal(deck.querySelector('[data-group="whole"]').hidden, true);
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo, action: 'whole-dismiss', args: [String(issue)] } }]);
  const refresh = () => w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  data.entries.stopped[0].triage = { diag: 'New signal' };
  delete card.onMain;
  delete card.triage;
  refresh();
  assert.ok(!row('blocked').classList.contains('ops-item'));
  assert.doesNotMatch(row('blocked').textContent, /Shut card/);
  assert.equal(row('stopped').querySelector('.diag-strip').textContent, 'New signal');
  assert.equal(row('whole').hidden, true);
  data.entries.whole[0].since = d.updatedAt;
  refresh();
  assert.equal(row('whole').hidden, false);
  assert.equal(deck.querySelector('[data-group="whole"]').hidden, false);
  assert.equal(row('whole').querySelector('button').textContent, 'Dismiss');
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('already dismissed') } };
  row('whole').querySelector('button').click();
  await settle();
  assert.equal(row('whole').hidden, false);
  assert.equal(deck.querySelector('[data-group="whole"]').hidden, false);
  assert.equal(row('whole').querySelector('button').disabled, false);
  assert.equal(row('whole').querySelector('.af-why').textContent, 'Not dismissed: already dismissed');
});

test('Needs You keeps untriaged cards, separates push failures and refreshes the selected deck on a panel event', () => {
  const d = full(), part = d.panels.needs, data = part.data;
  const [card] = data.cards.blocked;
  data.cards.blocked.push({ ...card, card: 'c3-14', issue: 14 }, { ...card, card: 'c4-15', issue: 15, push: true });
  data.entries.stopped = [{ repo: 'sample', title: 'Stopped' }];
  data.autopilot = { on: true, handledToday: 4 };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const deck = $(w, '.needs-deck-canvas');
  const tabs = () => Array.from(deck.querySelectorAll('.needs-subbar .tab'));
  const labels = ['All (6)', 'Questions (1)', 'Blocked (2)', 'Ops & Deps (2)', 'Held Intake (1)'];
  const blocked = ['blocked', 'blocked'], questions = ['decisions'], ops = ['pushes', 'stopped'], held = ['waiting'];
  const groups = [[...blocked, ...questions, ...ops, ...held], questions, blocked, ops, held];
  assert.deepEqual(tabs().map((b) => b.textContent), labels);
  labels.forEach((label, i) => {
    tabs()[i].click();
    assert.deepEqual(tabs().filter((b) => b.classList.contains('active')).map((b) => b.textContent), [label]);
    assert.equal(tabs()[i].getAttribute('aria-pressed'), 'true');
    const rows = deck.querySelectorAll('.group:not([hidden]):not([data-dock-off]) > .rows > li');
    assert.deepEqual(Array.from(rows, (r) => r.closest('.group').dataset.group).sort(), groups[i].sort(), label);
  });
  // A Rules click must reach the drawer listener and leave its trigger marked through a refresh.
  const pilot = $(w, '#btn-autopilot-drawer');
  assert.equal(pilot.textContent, 'Autopilot ON · 4 · Rules');
  let trigger;
  w.addEventListener('open-drawer', (e) => { trigger = e.target; }, { once: true });
  pilot.click();
  assert.equal(trigger, pilot);
  assert.ok(pilot.classList.contains('active'));
  data.cards.blocked.shift();
  data.autopilot.handledToday++;
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  assert.equal(deck.querySelector('.needs-hero .dock-count').textContent, '5 open');
  assert.deepEqual(tabs().map((b) => b.textContent), ['All (5)', 'Questions (1)', 'Blocked (1)', ...labels.slice(3)]);
  assert.ok(tabs()[4].classList.contains('active'));
  assert.equal(pilot.textContent, 'Autopilot ON · 5 · Rules');
  assert.ok(pilot.classList.contains('active'));
});

test('Row Shut card sends --done only for an already-on-main split part', async () => {
  // Bug it catches (#3790): row 'Shut card' dropped '--done' on already-on-main split parts.
  const d = full(), data = d.panels.needs.data;
  const repo = 'sample';
  data.cards.waiting = [];
  data.decisions = [];
  data.cards.asks = [];
  data.cards.blocked = [
    {
      repo, issue: 0, card: 'c2-part-0', title: 'Split part on main', onMain: true, part: { n: 1, of: 2 },
      triage: { safe: true, diag: 'Already on main.', recommended: { action: 'shut', args: ['c2-part-0', '--done'], label: 'Shut' } },
    },
    {
      repo, issue: 0, card: 'c2-plain-0', title: 'Plain card on main', onMain: true,
      triage: { safe: false, diag: 'Already on main.', recommended: { action: 'shut', args: ['c2-plain-0'], label: 'Shut' } },
    },
    {
      repo, issue: 0, card: 'c2-has-0', title: 'Split part the Foreman has', onMain: true, part: { n: 2, of: 2 },
      foreman: { note: 'Checks the part', ask: false, since: '2026-12-29T20:00:00Z' },
    },
  ];
  const w = live({ open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const rows = () => deck.querySelectorAll('[data-group="blocked"] .rows > li');
  assert.equal(rows().length, 2);
  rows()[0].querySelector('.rec-btn').click();
  await settle();
  rows()[1].querySelector('.rec-btn').click();
  await settle();
  // Bug it catches (#4512): the Foreman's row had Close, which records no landed part, so the parts after it never start.
  [...deck.querySelectorAll('[data-group="foremanHas"] .rows > li button')].find((b) => b.textContent === 'Shut card').click();
  await settle();
  assert.deepEqual(w.posts, [
    { url: 'control', body: { repo, action: 'shut', args: ['c2-part-0', '--done'] } },
    { url: 'control', body: { repo, action: 'shut', args: ['c2-plain-0'] } },
    { url: 'control', body: { repo, action: 'shut', args: ['c2-has-0', '--done'] } },
  ]);
});

// Bug it catches (#4512): a blocked card the Foreman has counted in Needs you (red pill 1, All/Blocked 1) and stayed
// under Blocked cards with Recommended instead of moving to its own Foreman has it group with quiet count and Custom….
test('A blocked card the Foreman has leaves Needs you counts and moves to Foreman has it', () => {
  const d = full(), part = d.panels.needs, data = part.data;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.cards.blocked = [{
    ...base,
    title: 'Fix `needs.js` count',
    foreman: { note: 'Running `conveyor.sh retry`', ask: false, since: base.since },
    triage: { diag: 'Review stopped.', recommended: { action: 'review', label: 'Review', args: [base.issue] } },
  }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const pill = $(w, '#pill-needs');
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 0');
  assert.ok(pill.classList.contains('zero'), 'pill is green when only Foreman-owned blocked cards remain');
  assert.equal(deck.querySelector('.needs-hero .dock-count').textContent, '0 open');
  assert.equal(deck.querySelector('[data-dock-filter="all"]').textContent, 'All (0)');
  const blockedBtn = deck.querySelector('[data-dock-filter="blocked"]');
  assert.equal(blockedBtn.textContent, 'Blocked (0)');
  // Bug it catches (#4512 E1): Blocked must stay enabled so the owner can open Foreman has it when count is 0.
  assert.equal(blockedBtn.disabled, false, 'Blocked filter stays enabled when Foreman has blocked cards');
  blockedBtn.click();
  frames(w);
  assert.equal(deck.querySelector('[data-dock-filter="blocked"]').getAttribute('aria-pressed'), 'true');
  assert.match(deck.querySelector('.foreman-only-empty').textContent, /Nothing needs you/);
  const sec = deck.querySelector('.dock-sec[data-dock-sec="foremanHas"]');
  assert.ok(sec && !sec.hidden && !sec.hasAttribute('data-dock-off'), 'Foreman has it section is visible under Blocked filter');
  assert.equal(sec.firstElementChild.textContent, 'Foreman has it');
  assert.equal(sec.lastElementChild.textContent, '1');
  assert.ok(sec.lastElementChild.classList.contains('chip-info'), 'Foreman has it count chip asks for nothing');
  const row = deck.querySelector('[data-group="foremanHas"] .rows > li');
  assert.ok(row, 'card is in Foreman has it group');
  assert.match(row.querySelector('.row-main').textContent, new RegExp(`#${base.issue}`));
  // Bug it catches (#4512 E5): title and Foreman note must use shared text renderer for backticks.
  assert.equal(row.querySelector('.title code.why-code')?.textContent, 'needs.js');
  assert.doesNotMatch(row.querySelector('.title').textContent, /`/);
  assert.equal(deck.querySelector('[data-group="blocked"]').hidden, true, 'Blocked cards group is hidden');
  assert.equal(row.querySelector('.foreman-note code.why-code')?.textContent, 'conveyor.sh retry');
  assert.doesNotMatch(row.querySelector('.foreman-note').textContent, /`/);
  assert.match(row.querySelector('.foreman-note').textContent, /^Foreman: Running conveyor\.sh retry · /);
  const more = row.querySelector(':scope > details.block-more');
  assert.equal(more.open, false, 'Why it blocked is folded');
  assert.equal(more.querySelector('summary').textContent, 'Why it blocked');
  // Bug it catches (#4512 E3): blocked card keeps its collapsed Inspect diff fold in Foreman has it.
  const diff = row.querySelector(':scope > details.diff-fold');
  assert.ok(diff && !diff.open, 'Inspect diff fold stays present and collapsed');
  assert.equal(row.querySelector('.rec-btn'), null, 'no Recommended button in Foreman has it');
  assert.ok([...row.querySelectorAll('button')].some((b) => b.textContent === 'Custom…'), 'Custom… stays available');
  // Bug it catches (#4512 E4): live retried/held event clears the note before the next snapshot in rows AND counts.
  data.retried = [{ repo: base.repo, card: base.card, held: true }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1');
  assert.equal(pill.classList.contains('zero'), false);
  assert.equal(deck.querySelector('.needs-hero .dock-count').textContent, '1 open');
  assert.equal(deck.querySelector('[data-dock-filter="all"]').textContent, 'All (1)');
  assert.equal(deck.querySelector('[data-dock-filter="blocked"]').textContent, 'Blocked (1)');
  assert.ok(deck.querySelector('[data-group="blocked"] .rows > li'));
  assert.equal(deck.querySelector('[data-group="foremanHas"]').hidden, true);
  data.retried = [];
  // A note that asks with no answers to choose is a blocked card with its block reason in the open, and counts as 1.
  data.cards.blocked[0] = { ...data.cards.blocked[0], foreman: { note: 'Retry now?', ask: true, since: base.since } };
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1');
  assert.equal(pill.classList.contains('zero'), false);
  const noAnswers = deck.querySelector('[data-group="blocked"] .rows > li');
  assert.match(noAnswers.querySelector('.reason').textContent, /^Waits for your answer: Retry now\?/);
  const openReasons = [...noAnswers.querySelectorAll(':scope > .reason')].slice(1);
  assert.ok(openReasons.length && openReasons.every((x) => x.textContent.trim()), 'the block reason shows outside the folds');
  assert.equal(noAnswers.querySelector('.fm-main').textContent, 'Open the Foreman');
  assert.equal(deck.querySelector('[data-group="foremanAsks"]').hidden, true);
  assert.equal(deck.querySelector('[data-group="foremanHas"]').hidden, true);
  // With no note (Foreman session ended), it goes to Blocked cards and counts as 1.
  data.cards.blocked[0] = { ...data.cards.blocked[0], foreman: null };
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1');
  assert.equal(pill.classList.contains('zero'), false);
  assert.ok(deck.querySelector('[data-group="blocked"] .rows > li'));
  assert.equal(deck.querySelector('[data-group="foremanHas"]').hidden, true);
  // Bug it catches (#4512 E7): moving a card between Blocked and Foreman has it preserves open Inspect diff and focus.
  const openDiff = deck.querySelector('[data-group="blocked"] .rows > li > details.diff-fold');
  const openSum = openDiff.querySelector('summary');
  openDiff.open = true;
  openSum.focus();
  assert.equal(w.document.activeElement, openSum);
  data.cards.blocked[0] = { ...data.cards.blocked[0], foreman: { note: 'Investigating', ask: false, since: base.since } };
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(deck.querySelector('[data-group="foremanHas"] .rows > li > details.diff-fold'), openDiff, 'Inspect diff node survives move to Foreman has it');
  assert.equal(openDiff.open, true, 'Inspect diff stays open in Foreman has it');
  assert.equal(w.document.activeElement, openSum, 'focus stays on Inspect diff summary in Foreman has it');
  data.cards.blocked[0] = { ...data.cards.blocked[0], foreman: { note: 'Retry now?', ask: true, since: base.since,
    question: { question: 'Retry now?', answers: [{ label: 'Yes', recommended: true }, { label: 'No' }] } } };
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(deck.querySelector('[data-group="foremanAsks"] .rows > li > details.diff-fold'), openDiff, 'Inspect diff node survives move to the questions');
  assert.equal(openDiff.open, true, 'Inspect diff stays open in the questions');
  assert.equal(w.document.activeElement, openSum, 'focus stays on Inspect diff summary in the questions');
  // Bug it catches (#4512 E6): non-push Foreman-owned card without a GitHub issue keeps non-Recommended actions.
  data.cards.blocked = [{ ...base, card: 'c4-0', issue: 0, name: 'Main is red (abc1234)',
    foreman: { note: 'Tracing red main', ask: false, since: base.since } }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const noIssueRow = deck.querySelector('[data-group="foremanHas"] .rows > li');
  assert.equal(noIssueRow.querySelector('.rec-btn'), null, 'no Recommended button on Foreman-owned card without issue');
  assert.deepEqual([...noIssueRow.querySelectorAll('.answer button')].map((b) => b.textContent), ['Retry', 'Stop this card']);
  // Bug it catches (#4512 E1): Foreman-owned blocked GitHub card keeps Land it, Fix, Hold and Custom… without Recommended.
  data.cards.blocked = [{
    ...base,
    repoUrl: 'https://github.com/example/sample',
    title: 'Fix `panels/needs.js:865` count',
    canLand: true,
    reason: 'worktree: the kept patch of card c2-13 could not be taken out of the worktree',
    foreman: { note: 'Checking', ask: false, since: base.since },
    triage: { diag: 'Blocked.', recommended: { action: 'retry', label: 'Retry', args: [base.issue] } },
  }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const fullRow = deck.querySelector('[data-group="foremanHas"] .rows > li');
  assert.equal(fullRow.querySelector('.rec-btn'), null, 'no Recommended button on Foreman-owned blocked card');
  assert.deepEqual([...fullRow.querySelectorAll('.answer:not(.custom-wrap) button')].map((b) => b.textContent), ['Retry', 'Stop this card', 'Land it', 'Fix', 'Hold', 'Custom…']);
  assert.equal(fullRow.querySelector('.custom-wrap').hidden, true);
  // Bug it catches (#4512 E5): updating surrounding title text keeps focus on a file link whose href stays the same.
  const titleLink = fullRow.querySelector('.row-main > .title a');
  assert.ok(titleLink, 'title file link is rendered');
  titleLink.focus();
  assert.equal(w.document.activeElement, titleLink);
  data.cards.blocked[0] = { ...data.cards.blocked[0], title: 'Fix `panels/needs.js:865` count now' };
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const afterLink = deck.querySelector('[data-group="foremanHas"] .rows > li .row-main > .title a');
  assert.equal(afterLink.getAttribute('href'), titleLink.getAttribute('href'));
  assert.equal(w.document.activeElement, afterLink, 'file link keeps focus after surrounding title edit');
  // Bug it catches (#4512 E1): Foreman-owned eligible split part keeps Change Done-when.
  data.cards.blocked = [{
    ...base,
    issue: 0,
    card: 'c2-part-1',
    name: 'Split part of #13',
    part: { n: 1, of: 2 },
    waitsOn: null,
    foreman: { note: 'Checking part', ask: false, since: base.since },
  }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const partRow = deck.querySelector('[data-group="foremanHas"] .rows > li');
  assert.deepEqual([...partRow.querySelectorAll('.answer button')].map((b) => b.textContent), ['Retry', 'Stop this card', 'Retry fresh', 'Change Done-when']);
});

// Bug it catches (fm-has follow-ups F1, F2, F3, F4):
// - F1: Foreman work note dropped Retry fresh from a GitHub card blocked at its dollar cap.
// - F2: Asking the Foreman again dropped a blocked push with an unanswered --ask note from Needs you counts.
// - F3: Hold left Custom… active on a Foreman-owned GitHub card, allowing comment-retry after hold acceptance.
// - F4: Title refresh moved focus off a still-connected second file link onto a newly added matching first link.
test('fm-has follow-ups keep cap Retry fresh, --ask push count, locked Custom… on Hold, and link focus', async () => {
  const d = full(), data = d.panels.needs.data, part = d.panels.needs;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  // F1 + F3 + F4 on a Foreman-owned GitHub card blocked at its dollar cap.
  data.cards.blocked = [{
    ...base,
    repoUrl: 'https://github.com/example/sample',
    title: 'Fix. See `panels/needs.js:865`.',
    foreman: { note: 'Checking cap', ask: false, since: base.since },
    triage: { diag: 'Reached the dollar cap.', recommended: { label: 'Bump to $30', action: 'retry', args: [base.issue, '--usd', 30] } },
  }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const pill = $(w, '#pill-needs');
  const fmRow = () => deck.querySelector('[data-group="foremanHas"] .rows > li');

  // F1: Retry fresh stays available and targets the issue with --fresh.
  const freshBtn = [...fmRow().querySelectorAll('.answer:not(.custom-wrap) button')].find((b) => b.textContent === 'Retry fresh');
  assert.ok(freshBtn, 'F1: dollar-cap card keeps Retry fresh in Foreman has it');
  freshBtn.click();
  freshBtn.click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: base.repo, action: 'retry', args: [String(base.issue), '--fresh'] } }]);
  // Fresh row without pending state for F4 and F3.
  data.retried = [];
  const nextCard = { ...data.cards.blocked[0], card: 'c2-cap-f3f4' };
  data.cards.blocked = [nextCard];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);

  // F4: Focus the link in the second sentence; adding the same link in the first sentence must not steal focus.
  const linksBefore = [...fmRow().querySelectorAll('.row-main > .title a')];
  assert.equal(linksBefore.length, 1);
  linksBefore[0].focus();
  assert.equal(w.document.activeElement, linksBefore[0]);
  data.cards.blocked = [{ ...nextCard, title: 'Fix `panels/needs.js:865`. See `panels/needs.js:865`.' }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const linksAfter = [...fmRow().querySelectorAll('.row-main > .title a')];
  assert.equal(linksAfter.length, 2);
  assert.equal(linksAfter[1], linksBefore[0], 'F4: second sentence link stays in the DOM');
  assert.equal(w.document.activeElement, linksBefore[0], 'F4: focus stays on the second link, not the new first link');

  // F3: Hold disables Custom…, its input, and Run after acceptance; a refused Hold re-enables them.
  const customToggle = [...fmRow().querySelectorAll('.triage button')].find((b) => b.textContent === 'Custom…');
  customToggle.click();
  const customInput = fmRow().querySelector('.custom-wrap input');
  const customRun = fmRow().querySelector('.custom-wrap .btn-primary');
  customInput.value = 'Retry with narrower scope';
  const holdBtn = [...fmRow().querySelectorAll('.answer button')].find((b) => b.textContent === 'Hold');
  w.reply = new Response('Hold refused', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  holdBtn.click();
  await settle();
  assert.equal(customToggle.disabled, false, 'F3: refused Hold re-enables Custom…');
  assert.equal(customInput.disabled, false, 'F3: refused Hold re-enables Custom… input');
  assert.equal(customRun.disabled, false, 'F3: refused Hold re-enables Custom… Run');
  w.posts.splice(0);
  w.reply = undefined;
  holdBtn.click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: base.repo, action: 'unblock', args: [String(base.issue)] } }]);
  assert.equal(customToggle.disabled, true, 'F3: accepted Hold disables Custom…');
  assert.equal(customInput.disabled, true, 'F3: accepted Hold disables Custom… input');
  assert.equal(customRun.disabled, true, 'F3: accepted Hold disables Custom… Run');
  customRun.click();
  await settle();
  assert.deepEqual(w.posts, [], 'F3: clicking Run after Hold sends no comment-retry');
  // Bug it catches (E1): live held event moves the card to Blocked cards before the next snapshot;
  // it must not replace disabled controls with an enabled triage bar or drop Undo.
  data.retried = [{ repo: base.repo, card: nextCard.card, held: true }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(deck.querySelector('[data-group="foremanHas"]').hidden, true, 'E1: held card leaves Foreman has it');
  const heldRow = deck.querySelector('[data-group="blocked"] .rows > li');
  assert.ok(heldRow, 'E1: held card moves to Blocked cards');
  assert.equal(heldRow.querySelector('.triage'), null, 'E1: held card renders no triage bar or Custom… in Blocked cards');
  assert.ok([...w.document.querySelectorAll('#toast-stack button')].some((b) => b.textContent === 'Undo'), 'E1: held card keeps Undo in the shared message after live held event');
  assert.equal([...heldRow.querySelectorAll('.answer button:not(.btn-undo)')].filter((b) => !b.hidden && !b.disabled).length, 0, 'E1: held card has no active action buttons');
  customRun.click();
  await settle();
  assert.deepEqual(w.posts, [], 'E1: clicking Run after live held event sends no comment-retry');
  // Dropping the Foreman note while the row is still pending must keep newly drawn triage controls disabled.
  data.retried = [];
  data.cards.blocked = [{ ...nextCard, foreman: null }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  const pendingRow = deck.querySelector('[data-group="blocked"] .rows > li');
  assert.ok(pendingRow.querySelector('.triage'), 'E1: triage bar drawn after note clears without retried');
  assert.ok([...pendingRow.querySelectorAll('.triage button:not(.save-rule), .triage input')].every((el) => el.disabled), 'E1: pending Hold disables all triage controls after note clears');
  assert.ok([...w.document.querySelectorAll('#toast-stack button')].some((b) => b.textContent === 'Undo'), 'E1: pending Hold keeps Undo in the shared message after note clears');
  const pendingRun = pendingRow.querySelector('.custom-wrap .btn-primary');
  pendingRun.click();
  await settle();
  assert.deepEqual(w.posts, [], 'E1: clicking Run while pending sends no comment-retry');

  // F2: Asking the Foreman again on a blocked push with an unanswered --ask note keeps it in Needs you counts.
  const pushId = 'c20261219T090000-sample-0';
  data.cards.blocked = [{
    repo: base.repo,
    since: base.since,
    issue: 0,
    name: 'Push',
    card: pushId,
    push: true,
    fix: { card: pushId, state: 'blocked' },
    title: '1 test file failed, and the fix is blocked',
    failedChecks: ['a.test'],
    reason: 'Build stopped',
    excerpt: '== a.test\nFAIL boom',
    foreman: { note: 'Retry or drop?', ask: true, since: '2020-01-01T00:00:00Z' },
  }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1');
  const askBtn = [...deck.querySelectorAll('[data-group="pushes"] .act-row button')].find((b) => b.textContent === 'Ask the Foreman');
  assert.ok(askBtn);
  askBtn.click();
  await settle();
  frames(w);
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { repo: base.repo, action: 'ask-push', args: [pushId] } }]);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1', 'F2: pill count keeps push row with unanswered --ask note');
  assert.equal(deck.querySelector('.needs-hero .dock-count').textContent, '1 open', 'F2: dock count keeps push row');
  assert.equal(deck.querySelector('[data-dock-filter="all"]').textContent, 'All (1)', 'F2: All filter keeps push row');
  const pushRow = deck.querySelector('[data-group="pushes"] .rows > li');
  assert.ok(pushRow && !pushRow.classList.contains('is-foreman'), 'F2: push row stays under Push, not Foreman has it');
  assert.equal(deck.querySelector('[data-group="foremanHas"]').hidden, true, 'F2: Foreman has it stays hidden');
});

// Bug it catches (self-heals h3baae27a5007): clicking Hold on a blocked GitHub card whose recommendation is Review
// lost the Undo bar when a live held: true update arrived before POST /control replied, because renewRow() dropped
// .answer unless is-pending was already set.
test('blocked Hold keeps Undo when live held: true arrives before POST /control replies', async () => {
  const d = full(), data = d.panels.needs.data, part = d.panels.needs;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.retried = [];
  data.cards.blocked = [{
    ...base,
    triage: { diag: 'Blocked.', recommended: { label: 'Review', action: 'review', args: [base.issue] } },
  }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  let resolvePost;
  w.reply = new Promise((resolve) => { resolvePost = resolve; });
  const holdBtn = [...deck.querySelectorAll('[data-group="blocked"] .answer button')].find((b) => b.textContent === 'Hold');
  assert.ok(holdBtn, 'Hold button present on blocked Review card');
  holdBtn.click();
  // Live watcher reports held: true before POST /control replies; redraw removes action bar from fresh row.
  data.retried = [{ repo: base.repo, card: base.card, held: true }];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  frames(w);
  assert.ok(deck.querySelector('[data-group="blocked"] .rows > li > .answer'), 'in-flight .answer stays attached');
  // Now resolve POST /control with ok.
  resolvePost(new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  const row = deck.querySelector('[data-group="blocked"] .rows > li');
  assert.ok(row.classList.contains('is-pending'), 'row becomes is-pending after reply');
  assert.equal(row.classList.contains('is-sending'), false, 'is-sending clears after reply');
  assert.ok([...w.document.querySelectorAll('#toast-stack button')].some((b) => b.textContent === 'Undo'), 'Undo button renders in the shared message');
});

// Bug it catches (#4644 slice 2 D1): blocked card Retry showed "Sending…" in a separate note instead of
// Retrying in the pressed button after confirmation, and hid the result when the row became pending or left.
test('blocked Retry shows Retrying after confirmation, then reports the result in the shared message', async () => {
  const d = full(), data = d.panels.needs.data;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.retried = [];
  data.cards.blocked = [{ ...base }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  let resolvePost;
  w.reply = new Promise((resolve) => { resolvePost = resolve; });
  const retry = [...deck.querySelectorAll('[data-group="blocked"] .answer button')].find((b) => b.textContent === 'Retry');
  assert.ok(retry);
  // First click arms confirmation without starting the request.
  retry.click();
  assert.match(retry.textContent, /^Click again to retry/);
  assert.equal(w.posts.length, 0);
  // Second click sends and shows Retrying in the button with no legacy note.
  retry.click();
  assert.equal(retry.textContent, 'Retrying');
  assert.ok(retry.classList.contains('is-run'));
  assert.equal(retry.disabled, true);
  assert.equal(retry.closest('.answer').querySelector('.answer-note'), null);
  resolvePost(new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  const toast = w.document.querySelector('#toast-stack .toast.ok');
  assert.ok(toast, 'shared toast shows result once the row becomes pending and buttons hide');
  assert.match(toast.textContent, /Retried/);
  assert.match(toast.textContent, /leaves Needs you in about a minute/);
});

// Bug it catches (E2): undoing Queue (release) on a held pipeline issue left ACT_FEEDBACK active with keepDisabled,
// so the restored button showed Queued or stayed disabled after the 2.5 s timer fired.
async function checkPipelineQueueUndo(afterTimer) {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.blocked = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.decisions = [];
  data.retried = [];
  data.cards.pipeline = [{ repo: 'sample', issue: 77, title: 'Pipeline tweak', reason: 'Touches pipeline' }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const queue = [...deck.querySelectorAll('[data-group="pipeline"] .answer button')].find((b) => b.textContent === 'Queue');
  assert.ok(queue);
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  queue.click();
  await settle();
  await settle();
  if (afterTimer) {
    const fbKey = `needs:issue:sample:77:release`;
    w.ACT_FEEDBACK.clear(fbKey);
    // Simulate clearState running after 2.5 s with keepDisabled: true.
    queue.disabled = true;
    queue.textContent = 'Queued';
  }
  const undo = [...w.document.querySelectorAll('#toast-stack button')].find((b) => b.textContent === 'Undo');
  assert.ok(undo, `Undo toast present (afterTimer=${afterTimer})`);
  undo.click();
  await settle();
  await settle();
  assert.equal(queue.textContent, 'Queue', `label restored (afterTimer=${afterTimer})`);
  assert.equal(queue.disabled, false, `button re-enabled (afterTimer=${afterTimer})`);
  assert.equal(queue.hidden, false, `button visible (afterTimer=${afterTimer})`);
  assert.equal(queue.classList.contains('is-ok'), false, `is-ok cleared (afterTimer=${afterTimer})`);
}
test('pipeline Queue Undo restores an enabled Queue button before the ok timer', () => checkPipelineQueueUndo(false));
test('pipeline Queue Undo restores an enabled Queue button after the ok timer', () => checkPipelineQueueUndo(true));

// Bug it catches (F5): a needs refresh replaced the pipeline row's .answer box before Undo ran, so runUndo updated
// the detached old button and left the live Queue button disabled and labeled Queued with is-pending on the row.
test('pipeline Queue Undo restores live Queue button after snapshot replaces action bar', async () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.blocked = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.decisions = [];
  data.retried = [];
  data.cards.pipeline = [{ repo: 'sample', issue: 77, title: 'Pipeline tweak', reason: 'Touches pipeline' }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const queueBtn = () => deck.querySelector('[data-group="pipeline"] button[data-act="release"]');
  const oldQueue = queueBtn();
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  oldQueue.click();
  await settle();
  await settle();
  // Trigger a needs panel refresh while fbKey is in ACT_FEEDBACK so renewRow replaces .answer.
  const d2 = structuredClone(d);
  d2.panels.needs.data.cards.pipeline[0].reason = 'Updated reason';
  w.sources[0].emit('panel', { id: 'needs', part: d2.panels.needs, updatedAt: d2.updatedAt });
  const liveQueue = queueBtn();
  assert.notEqual(liveQueue, oldQueue, 'refresh replaced the pipeline action bar');
  const undo = [...w.document.querySelectorAll('#toast-stack button')].find((b) => b.textContent === 'Undo');
  assert.ok(undo, 'Undo toast present after refresh');
  undo.click();
  await settle();
  await settle();
  assert.equal(liveQueue.textContent, 'Queue');
  assert.equal(liveQueue.disabled, false);
  assert.equal(liveQueue.hidden, false);
  assert.equal(liveQueue.classList.contains('is-ok'), false);
  assert.equal(liveQueue.closest('li').classList.contains('is-pending'), false);
});

// Bug it catches (E3): submitting an empty answer on a triaged decision wrote the validation note to a detached element.
test('triaged decision empty answer shows validation note in the row', () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.blocked = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions[0].triage = { diag: 'Pick one.', recommended: { label: 'Answer', action: 'answer', args: [data.decisions[0].id] } };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const row = deck.querySelector('[data-group="decisions"] .triage');
  row.querySelector('.rec-btn').click();
  row.querySelector('.custom-wrap .btn-primary').click();
  const note = row.querySelector('.answer-note');
  assert.ok(note && note.isConnected, 'validation note attached inside triage');
  assert.equal(note.hidden, false);
  assert.match(note.textContent, /Type an answer first/);
});

// Bug it catches (E5): switching decision options after a refusal reused one fbKey, leaving Try again/.af-why on the
// first button and relabeling the second button with the first button's origLabel on a taken warning.
test('switching decision options after a refusal clears prior button state and preserves second option label', async () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.blocked = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions[0].options = ['Yes', 'No'];
  data.decisions[0].proposedDefault = 'Yes';
  delete data.decisions[0].triage;
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const [opt0, opt1] = deck.querySelectorAll('[data-group="decisions"] .btn-option');
  w.reply = new Response('Conflict', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  opt0.click();
  await settle();
  await settle();
  assert.equal(opt0.textContent, 'Try again');
  w.reply = new Response('Saved; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  opt1.click();
  await settle();
  await settle();
  assert.match(opt0.textContent, /^Yes/);
  assert.equal(opt0.parentElement.querySelector(`.af-why[data-for-focus="${opt0.dataset.focus}"]`), null);
  assert.equal(opt1.textContent, 'No');
  assert.equal(opt1.disabled, true);
});

// Bug it catches (E6): retrying a failed Custom instruction after editing text left the prior bad state orphaned,
// showing a stale red error toast on a later snapshot.
test('retrying a failed Custom instruction with new text clears the old failure state', async () => {
  const d = full(), data = d.panels.needs.data;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.retried = [];
  data.cards.blocked = [{ ...base, triage: { diag: 'Failed.', recommended: { label: 'Retry', action: 'retry', args: [base.issue] } } }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const triage = deck.querySelector('[data-group="blocked"] .triage');
  [...triage.querySelectorAll('button')].find((b) => b.textContent === 'Custom…').click();
  const field = triage.querySelector('.custom-wrap input');
  const run = triage.querySelector('.custom-wrap .btn-primary');
  field.value = 'Try A';
  w.reply = new Response('Conflict', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  run.click();
  await settle();
  await settle();
  assert.equal(run.textContent, 'Try again');
  field.value = 'Try B';
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  run.click();
  await settle();
  await settle();
  assert.equal(run.textContent, '✓ Retried');
  // Hide the Action Dock so an orphaned failure state is hidden and would emit a stale red toast on snapshot.
  w.CT_OVERLAYS.showDock(false);
  assert.equal(Boolean(run.closest('[hidden]')), true);
  w.ACT_FEEDBACK.onSnapshot();
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null);
});

// Bug it catches (D4): Run N Safe Recommended did not count answered actions, show item outcomes/refusal reasons,
// retry only failed actions, or prevent a batch and row press from sending the same recommendation twice.
test('Run Safe Recommended counts answered actions, shows outcomes and reasons, retries only failed, and prevents duplicate sends', async () => {
  const d = full(), part = d.panels.needs, cards = part.data.cards.blocked;
  cards.length = 0;
  const add = (issue, action, args) => cards.push({
    repo: 'sample', since: d.updatedAt, issue, card: `c4-${issue}`, title: `Card ${issue}`,
    triage: { safe: true, recommended: { action, args } },
  });
  add(21, 'comment-retry', [21, 'First']);
  add(22, 'shut', ['c4-22']);
  add(23, 'push-now', []);
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const deck = $(w, '.needs-deck-canvas');
  const run = $(w, '#btn-run-safe');
  const pending = [];
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return new Promise((resolve) => pending.push({ body, resolve }));
  };
  run.click();
  await settle();
  assert.match(run.textContent, /Running 1 of 3/);
  // Pressing the in-flight row's button must not send a second POST.
  await twice(btn(blockedRow(w, 21), 'Retry'));
  assert.equal(w.posts.length, 1, 'batch and row press did not double-send the in-flight item');
  // Item 1 succeeds: count advances to 2 of 3.
  pending.shift().resolve({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.match(run.textContent, /Running 2 of 3/);
  // Item 2 refuses with a reason.
  pending.shift().resolve({ ok: false, status: 409, text: async () => 'card still active' });
  await settle(); await settle();
  assert.match(run.textContent, /Running 3 of 3/);
  // Item 3 succeeds.
  pending.shift().resolve({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  const bar = $(w, '.needs-deck-canvas .batch-bar');
  assert.equal(bar.hidden, false, 'batch bar stays visible after partial failure');
  assert.equal(run.textContent, 'Try the 1 again');
  assert.equal(bar.querySelector('.af-sum').textContent, '2 done, 1 failed');
  const items = Array.from(bar.querySelectorAll('.batch-items > li'));
  assert.equal(items.length, 3);
  assert.match(items[1].textContent, /Failed.*card still active/);
  // Retry sends only item 2 (the failed shut).
  w.posts.length = 0;
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return { ok: true, status: 200, text: async () => 'ok' };
  };
  run.click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { repo: 'sample', action: 'shut', args: ['c4-22'] } }]);
  assert.equal(bar.hidden, true, 'bar hides once retry completes the failed action');
  assert.match(w.document.querySelector('#toast-stack').textContent, /1 action done/);
});

// Bug it catches (E7): a 5xx "ruling NOT logged" reply (taken: true, ok: false) cleared BATCH_KEY in paint()
// and hid the failure reason, or allowed resending an already-taken action.
test('Run Safe Recommended keeps taken 5xx ruling NOT logged failure visible and blocks resending it', async () => {
  const d = full(), part = d.panels.needs, cards = part.data.cards.blocked;
  cards.length = 0;
  cards.push({
    repo: 'sample', since: d.updatedAt, issue: 31, card: 'c4-31', title: 'Card 31',
    triage: { safe: true, recommended: { action: 'shut', args: ['c4-31'] } },
  });
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return { ok: false, status: 500, text: async () => 'done, but ruling NOT logged' };
  };
  const run = $(w, '#btn-run-safe');
  run.click();
  await settle(); await settle();
  const bar = $(w, '.needs-deck-canvas .batch-bar');
  assert.equal(bar.hidden, false, 'batch bar stays visible for taken failure');
  assert.equal(run.disabled, true, 'taken action cannot be retried or resent');
  assert.match(bar.querySelector('.batch-items').textContent, /Failed.*ruling NOT logged/);
  assert.match(w.ACT_FEEDBACK.stateOf('needs:run-safe').reason, /ruling NOT logged/);
  run.click();
  await settle();
  assert.equal(w.posts.length, 1, 'clicking disabled bar button does not resend taken action');
});

// Bug it catches (F3, F1): ACT_FEEDBACK.sync(document) overwrote needs-ask's non-retryable taken #btn-run-safe
// back to an enabled Try again button wired to c.retryKeys when st.retryKeys was empty, both when remaining === 0
// and when a new unattempted safe recommendation arrived.
test('ACT_FEEDBACK.sync preserves Run Safe Recommended button after a taken 5xx failure and never falls back to c.retryKeys', async () => {
  const d = full(), part = d.panels.needs, cards = part.data.cards.blocked;
  cards.length = 0;
  cards.push({
    repo: 'sample', since: d.updatedAt, issue: 31, card: 'c4-31', title: 'Card 31',
    triage: { safe: true, recommended: { action: 'shut', args: ['c4-31'] } },
  });
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    if (body.args[0] === 'c4-31') {
      return { ok: false, status: 500, text: async () => 'done, but ruling NOT logged' };
    }
    return { ok: true, status: 200, text: async () => 'ok' };
  };
  const run = $(w, '#btn-run-safe');
  run.click();
  await settle(); await settle();
  assert.equal(run.disabled, true);
  assert.equal(run.textContent, 'Run 0 Safe Recommended');
  w.ACT_FEEDBACK.sync(w.document);
  assert.equal(run.disabled, true, 'sync(document) must not re-enable taken Run 0 Safe Recommended');
  assert.equal(run.textContent, 'Run 0 Safe Recommended', 'sync(document) must not relabel button as Try again');
  assert.equal(run.dataset.afRetry, undefined, 'taken failure must not leave data-af-retry');
  run.click();
  await settle();
  assert.equal(w.posts.length, 1, 'clicking after sync(document) must not resend taken action');

  // When a new unattempted safe item arrives, sync(document) must keep Run 1 Safe Recommended enabled and clickable.
  cards.push({
    repo: 'sample', since: d.updatedAt, issue: 32, card: 'c4-32', title: 'Card 32',
    triage: { safe: true, recommended: { action: 'shut', args: ['c4-32'] } },
  });
  w.sources[0].emit('panel', { id: 'needs', part: d.panels.needs, updatedAt: d.updatedAt });
  await settle();
  assert.equal(run.disabled, false);
  assert.equal(run.textContent, 'Run 1 Safe Recommended');
  w.ACT_FEEDBACK.sync(w.document);
  assert.equal(run.disabled, false, 'sync(document) keeps Run 1 Safe Recommended enabled');
  assert.equal(run.textContent, 'Run 1 Safe Recommended', 'sync(document) must not replace Run 1 Safe Recommended with Try again');
  run.click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args[0]), ['c4-31', 'c4-32'], 'Run 1 Safe Recommended sends only the new item');

  // Direct paintButton guard: customOutcomes with explicit retryKeys: [] must not invoke onRetry with c.retryKeys.
  const customBtn = w.document.createElement('button');
  customBtn.type = 'button';
  customBtn.textContent = 'Run';
  customBtn.dataset.focus = 'custom-empty-retry';
  w.document.body.append(customBtn);
  const retriedWith = [];
  const ctrl = w.ACT_FEEDBACK.start({
    key: 'custom-empty-retry', focus: 'custom-empty-retry', btn: customBtn,
    items: ['a'], hasRows: true, customOutcomes: true,
    onRetry: (keys) => retriedWith.push(keys),
  });
  ctrl.fail({
    outcomes: new Map([['a', { state: 'not-filed', reason: 'taken' }]]),
    retryKeys: [],
    summary: '1 failed',
    reason: 'taken',
  });
  customBtn.click();
  assert.equal(retriedWith.length, 0, 'customOutcomes with empty retryKeys must not fall back to c.retryKeys');
  assert.equal(customBtn.disabled, true, 'customOutcomes with empty retryKeys stays disabled');
  assert.notEqual(customBtn.textContent, 'Try again');
  w.ACT_FEEDBACK.clear('custom-empty-retry');
  customBtn.remove();
});

// Bug it catches (F2): starting Hold after a failed Retry on a blocked row left the old Retry failure state active,
// so onSnapshot() opened a stale red toast once the row turned .is-pending.
test('issueActions clears failed sibling state when another action succeeds', async () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.retried = [];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const retry = deck.querySelector('[data-group="blocked"] button[data-act="retry"]');
  const hold = deck.querySelector('[data-group="blocked"] button[data-act="unblock"]');
  w.reply = new Response('Conflict', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  retry.click();
  retry.click();
  await settle(); await settle();
  assert.equal(retry.textContent, 'Try again');
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  hold.click();
  await settle(); await settle();
  assert.equal(hold.closest('li').classList.contains('is-pending'), true);
  w.ACT_FEEDBACK.onSnapshot();
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null);
});

// Bug it catches (F2): starting Decline after a failed Approve in yesActions left the failed Approve state active,
// so onSnapshot() opened a stale red toast once the row turned .is-pending.
test('yesActions clears failed sibling state when another action succeeds', async () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.blocked = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const approve = deck.querySelector('[data-group="waiting"] button[data-act="approve"]');
  const decline = deck.querySelector('[data-group="waiting"] button[data-act="decline"]');
  const why = deck.querySelector('[data-group="waiting"] input[aria-label^="Why not"]');
  w.reply = new Response('Conflict', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  approve.click();
  approve.click();
  await settle(); await settle();
  assert.equal(approve.textContent, 'Try again');
  why.value = 'Not now';
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  decline.click();
  decline.click();
  await settle(); await settle();
  assert.equal(decline.closest('li').classList.contains('is-pending'), true);
  w.ACT_FEEDBACK.onSnapshot();
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null);
});

// Bug it catches (F2): pressing option 2 after option 1 failed in askRow left option 1's bad state active,
// so onSnapshot() opened a stale red toast once the row turned .is-pending.
test('askRow clears failed sibling state when another option succeeds', async () => {
  const d = full(), data = d.panels.needs.data;
  data.cards.waiting = [];
  data.cards.blocked = [];
  data.cards.before = [];
  data.cards.pipeline = [];
  data.decisions = [];
  data.cards.asks = [{ repo: 'sample', card: 'c3-17', title: 'Format choice', since: d.updatedAt, question: 'Which format?', options: ['CSV', 'PDF'] }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');
  const [opt1, opt2] = deck.querySelectorAll('[data-group="asks"] .btn-option');
  w.reply = new Response('Conflict', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  opt1.click();
  await settle(); await settle();
  assert.equal(opt1.textContent, 'Try again');
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  opt2.click();
  await settle(); await settle();
  assert.equal(opt2.closest('li').classList.contains('is-pending'), true);
  w.ACT_FEEDBACK.onSnapshot();
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null);
});

// Bug it catches (F3): taken 500 responses were prefixed with Not done/Not dismissed/Not undone in needs-amend,
// wholeDismissControls, standingControls, and pipeline Queue Undo.
test('taken 500 omits Not done/dismissed/undone prefix on amend, wholeDismiss, standing, and runUndo', async () => {
  const d = full(), data = d.panels.needs.data;
  const base = data.cards.blocked[0];
  data.cards.waiting = [];
  data.cards.asks = [];
  data.cards.before = [];
  data.decisions = [];
  data.retried = [];
  data.cards.blocked = [
    { ...base, issue: 0, card: 'c2-part1', name: 'Split part of #13', part: { n: 1, of: 2 } },
    { ...base, triage: { diag: 'Failed.', recommended: { label: 'Retry', action: 'retry', args: [base.issue] }, alwaysRule: { kind: 'first-test-retry', label: 'Always retry' } } },
  ];
  if (!Array.isArray(data.kinds)) data.kinds = [];
  if (!data.kinds.some((k) => k.kind === 'whole')) data.kinds.push({ kind: 'whole', title: 'Whole review failed' });
  data.entries = { ...(data.entries || {}), whole: [{ repo: 'sample', issue: 88, title: 'Whole review failed', since: d.updatedAt }] };
  data.cards.pipeline = [{ repo: 'sample', issue: 77, title: 'Pipeline tweak', reason: 'Touches pipeline' }];
  const w = live({ query: '?tab=overview', open: ['needs'] }, d), deck = $(w, '.needs-deck-canvas');

  // needs-amend
  const amendBox = deck.querySelector('.part-amend');
  amendBox.querySelector('textarea').value = '- New item';
  const amendBtn = amendBox.querySelector('button');
  w.reply = new Response('amended; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  amendBtn.click();
  await settle(); await settle();
  assert.equal(amendBtn.parentElement.querySelector(`.af-why[data-for-focus="${amendBtn.dataset.focus}"]`)?.textContent, 'amended; ruling NOT logged');

  // standingControls
  const saveRule = deck.querySelector('[data-group="blocked"] .save-rule');
  w.reply = new Response('saved rule; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  saveRule.click();
  await settle(); await settle();
  assert.equal(saveRule.parentElement.querySelector(`.af-why[data-for-focus="${saveRule.dataset.focus}"]`)?.textContent, 'saved rule; ruling NOT logged');

  // wholeDismissControls
  const dismiss = deck.querySelector('[data-group="whole"] button');
  w.reply = new Response('dismissed #88; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  dismiss.click();
  await settle(); await settle();
  assert.equal(dismiss.parentElement.querySelector(`.af-why[data-for-focus="${dismiss.dataset.focus}"]`)?.textContent, 'dismissed #88; ruling NOT logged');

  // runUndo
  const queue = deck.querySelector('[data-group="pipeline"] button[data-act="release"]');
  w.reply = new Response('ok', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  queue.click();
  await settle(); await settle();
  const undo = [...w.document.querySelectorAll('#toast-stack button')].find((b) => b.textContent === 'Undo');
  w.reply = new Response('held #77; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  undo.click();
  await settle(); await settle();
  const warnToast = w.document.querySelector('#toast-stack .toast.warn');
  assert.ok(warnToast, 'taken Undo shows warn toast');
  assert.doesNotMatch(warnToast.textContent, /Not undone:/);
  assert.match(warnToast.textContent, /held #77; ruling NOT logged/);
});

// Issue 4811: the Foreman's question on a blocked card, its only item.
function asking(question = {}) {
  const d = full(), part = d.panels.needs, { data } = part, since = '2026-12-30T10:00:00Z';
  Object.assign(data.cards, { waiting: [], asks: [], before: [], pipeline: [] });
  data.decisions = [];
  const c = data.cards.blocked[0] = { ...data.cards.blocked[0], foreman: { note: 'Take the sound out?', ask: true, since, question: {
    does: 'Plays a sound.', wrong: 'The file is missing.', question: 'Take the sound out?',
    answers: [{ label: 'Keep it', does: 'Fixes the file.' }, { label: 'Take it out', does: 'Lands the rest.', recommended: true }], ...question } } };
  const w = live({ query: '?tab=overview', open: ['needs'] }, d);
  const row = () => $(w, '[data-group="foremanAsks"] .rows > li');
  const body = (text, ...typed) => ({ url: 'control', body: { repo: c.repo, action: 'answer-foreman', args: [c.card, c.foreman.since, text, ...typed] } });
  return { d, c, w, row, body, emit: () => w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt }) };
}

// Bugs it catches: a second click, or a click on another answer, sends a second answer while the first is on its way; the
// recommended answer not first; a refused answer that leaves the question with no reason and no button.
test('A click on an answer of the Foreman’s question sends it one time, and a refusal gives the answers back', async () => {
  for (const [i, label] of [[0, 'Take it out'], [1, 'Keep it']]) {
    const { w, row, body } = asking(), answers = [...row().querySelectorAll('.fm-answer')];
    assert.match(answers[0].textContent, /^Take it out.*Recommended/);
    let reply;
    w.reply = new Promise((resolve) => { reply = resolve; });
    answers[i].click(); answers[i].click(); answers[1 - i].click();
    assert.ok([...answers, btn(row(), 'Send')].every((b) => b.disabled), 'off until the reply');
    await settle();
    assert.deepEqual(w.posts, [body(label)]);
    reply(new Response('The card has a newer question.', { status: 409, headers: { 'Content-Type': 'text/plain' } }));
    await settle(); await settle();
    assert.match(row().textContent, /Not sent: The card has a newer question\./);
    assert.ok(answers.every((b) => !b.disabled), 'the answers can be used again');
    w.reply = undefined;
    answers[1 - i].click();
    await settle(); await settle();
    assert.equal(w.posts.length, 2);
    assert.match(row().textContent, /You answered: /);
    assert.ok(answers.every((b) => b.disabled), 'an answer taken is final');
  }
});

// Bug it catches: a question whose since is no clock time (foremanwhy(), conveyor/lib/foremanfirst.sh) shows an age read
// from it in place of the time it was asked, or its answer goes with that time, which the record refuses.
test('A question of the Foreman shows the time it was asked, and its answer goes with its since', async () => {
  const { c, w, row, body, emit } = asking();
  Object.assign(c.foreman, { since: '2026-12-30T34:00:09Z', askedAt: '2026-12-30T10:00:09Z' }); emit();
  assert.equal(row().querySelector('time').dataset.since, c.foreman.askedAt);
  assert.doesNotMatch(row().textContent, /time not read|NaN/);
  row().querySelector('.fm-answer').click();
  await settle();
  assert.deepEqual(w.posts, [body('Take it out')]);
});

// Bugs it catches: a question drawn again while its answer is on its way stays off for ever once the answer is refused;
// typed words that read as an answer sent as that answer.
test('A refusal gives back the controls of a question that new data drew again, and typed words go as typed', async () => {
  const { c, w, row, body, emit } = asking(), field = () => row().querySelector('.fm-own input');
  let reply;
  w.reply = new Promise((resolve) => { reply = resolve; });
  field().value = 'Keep it'; field().dispatchEvent(new w.Event('input', { bubbles: true }));
  const sent = btn(row(), 'Send');
  sent.click();
  c.foreman.question.answers = c.foreman.question.answers.map((a) => ({ ...a, does: 'New words.' }));
  emit(); frames(w);
  const controls = () => [...row().querySelectorAll('.fm-answer, .fm-own button, .fm-own input')];
  assert.match(row().textContent, /New words\./);
  assert.ok(controls().every((x) => x.disabled), 'off while the answer is on its way');
  reply(new Response('The card is not blocked now.', { status: 409, headers: { 'Content-Type': 'text/plain' } }));
  await settle(); await settle();
  assert.ok(controls().every((x) => !x.disabled), 'on again after the refusal');
  assert.match(row().textContent, /Not sent: The card is not blocked now\./);
  assert.equal(field().value, 'Keep it');
  assert.deepEqual(w.posts, [body('Keep it', '--typed')]);
});

// Bugs it catches: markup in a question, its card or an answer drawn as HTML; new data that drops the typed answer, the
// focus or an open fold.
test('The Foreman’s question shows its text as text and keeps the typed answer, the focus and the folds through new data', async () => {
  const bad = '<img src=x onerror=alert(1)>';
  const { c, w, row, body, emit } = asking({ question: `Take ${bad} out?`, does: bad, wrong: bad, answers: [{ label: bad, does: bad }, { label: 'No' }] });
  assert.equal(row().querySelector('img'), null);
  assert.ok(row().querySelector('.fm-question').textContent.includes(bad));
  assert.ok(row().querySelector('.fm-answer').textContent.includes(bad));
  const field = row().querySelector('.fm-own input'), why = row().querySelector('.block-more');
  field.focus(); field.value = 'Use the old file'; field.dispatchEvent(new w.Event('input', { bubbles: true }));
  why.open = true;
  c.title = 'A new title';
  emit(); frames(w);
  assert.match(row().querySelector('.title').textContent, /A new title/);
  const now = row().querySelector('.fm-own input');
  assert.equal(now.value, 'Use the old file');
  assert.equal(w.document.activeElement, now);
  assert.ok(row().querySelector('.block-more').open);
  btn(row(), 'Send').click();
  await settle();
  assert.deepEqual(w.posts, [body('Use the old file', '--typed')]);
  // A question put again is a new one: it can be answered, and its answer names its own time.
  c.foreman = { ...c.foreman, since: '2026-12-30T11:00:00Z' };
  emit(); frames(w);
  w.posts.length = 0;
  [...row().querySelectorAll('.fm-answer')].at(-1).click();
  await settle();
  assert.deepEqual(w.posts, [body('No')]);
});

// Bugs it catches: the main button starts a second Foreman for a card whose Foreman runs, or names no card; Retry or
// Recommended back in the open; an answered card that asks for something.
test('A blocked card with no question has one main button to the Foreman, and an answered one has none', () => {
  const { d, c, w, emit } = asking(), item = () => blockedRow(w, c.issue);
  const href = `/terminal?open=foreman&repo=${encodeURIComponent(c.repo)}&card=${encodeURIComponent(c.card)}`;
  for (const [foremanWhy, label] of [['no Foreman runs', 'Start the Foreman on this card'], ['the Foreman did not respond', 'Open the Foreman'], [undefined, 'Start the Foreman on this card']]) {
    Object.assign(c, { foreman: null, foremanWhy });
    emit(); frames(w);
    const open = [...item().querySelectorAll('button, a[role="button"]')].filter((b) => !b.closest('details'));
    assert.deepEqual(open.map((b) => [b.textContent, b.getAttribute('href')]), [[label, href]]);
    assert.ok(btn(item().querySelector('.fm-more'), 'Retry') && btn(item().querySelector('.fm-more'), 'Stop this card'));
  }
  const { cards } = d.panels.needs.data;
  cards.answered = [{ repo: c.repo, issue: 40, card: 'c1-40', title: 'Sound', at: new Date(w.clock).toISOString(), answer: 'Keep it', step: 'retry' }];
  cards.blocked = [];
  emit(); frames(w);
  const done = $(w, '[data-group="foremanDone"] .rows > li');
  assert.match(done.textContent, /You answered: Keep it.*Card started again from its kept work/);
  // Bug: a question that can still be open in the session (no session: true in its record) was said to be closed there.
  assert.equal(done.querySelector('.fm-did li:last-child').textContent, 'Question closed');
  // Bug: the page's clock wrote a plain age over the line, or left "in 1 hour" there for the whole hour.
  tick(w, 10 * 60e3);
  assert.match($(w, '[data-group="foremanDone"] .row-meta').textContent, /answered 10 min ago · leaves this list in 50 min$/);
  assert.equal(done.querySelector('button'), null);
  assert.equal($(w, '.needs-hero .dock-count').textContent, '0 open');
});

// Bugs it catches (#4811): More closed on a card that no Foreman looks at, which hides Retry and Stop this card; new data
// that opens it again after the owner closed it; More open while the Foreman has the card.
for (const [foreman, foremanWhy, open] of [[null, 'no Foreman runs', true], [null, 'the Foreman did not respond', true], [{ note: 'Reads it', ask: false, since: '2026-12-30T10:00:00Z' }, undefined, false]]) {
  test(`More starts ${open ? 'open' : 'closed'} on a blocked card: ${foremanWhy || 'the Foreman has it'}`, () => {
    const { c, w, emit } = asking(), group = foreman ? 'foremanHas' : 'blocked', more = () => $(w, `[data-group="${group}"] .fm-more`);
    Object.assign(c, { foreman, foremanWhy });
    emit(); frames(w);
    assert.equal(more().open, open);
    more().open = false;
    c.title = 'A new title';
    emit(); frames(w);
    assert.match($(w, `[data-group="${group}"] .title`).textContent, /A new title/);
    assert.equal(more().open, false);
  });
}

// The four states of #4811's approved mockup (needs-mockup.html), in its order: what Needs you holds in each. The card's
// number and title, the question and its answers are the mockup's own, so each state is compared with all its controls.
const HTML = (name) => fileURLToPath(new URL(name, import.meta.url)), textOf = (root, sel) => root.querySelector(sel).textContent;
const STATES = {
  'a question': (mock, at) => {
    const [does, wrong] = [...mock.querySelectorAll('dd')].map((x) => x.textContent), question = textOf(mock, '.mk-q');
    const [first, second, ...rest] = [...mock.querySelectorAll('.mk-opt')].map((x) => ({ label: x.querySelector('.mk-ot').firstChild.data, does: textOf(x, '.mk-od'), recommended: x.classList.contains('rec') }));
    return { blocked: { foreman: { note: question, ask: true, since: at, question: { does, wrong, question, answers: [second, first, ...rest] } } } };
  },
  'an answer': (mock, at) => ({ answered: { at, question: 'One install?', answer: 'No, retry with one install for each computer', step: 'retry', instruction: true, adds: 'limit', session: true } }),
  'the Foreman has it': (mock, at) => ({ blocked: { foreman: { note: 'Reading the findings', ask: false, since: at } } }),
  'no Foreman': () => ({ blocked: { foreman: null, foremanWhy: 'no Foreman runs' } }),
};
// seen(root): what a reader sees of it: a closed fold shows its summary alone, and an accessible name is not a label.
function seen(root) {
  const copy = root.cloneNode(true);
  copy.querySelectorAll('details:not([open]) > :not(summary)').forEach((x) => x.remove());
  copy.querySelectorAll('[aria-label]').forEach((x) => x.removeAttribute('aria-label'));
  return copy;
}
// fieldsOf(root): each text field it shows, with the control after it. items() reads no text field.
const fieldsOf = (root) => [...root.querySelectorAll('input[type="text"], input:not([type]), textarea')].filter((x) => !x.closest('[hidden]'))
  .map((x) => [x.getAttribute('aria-label'), x.placeholder, x.nextElementSibling?.textContent]);
// receiptOf(root): the lines of its answer receipt: the answer, each thing done, and its times, whole after the project.
const receiptOf = (root) => [...root.querySelectorAll('p > strong, li li, article li')].map((x) => x.textContent)
  .concat([...root.querySelectorAll('article > p:last-child, .fm-item > .row-meta')].map((x) => x.textContent.slice(x.textContent.indexOf('answered '))));
// Bugs it catches (#4811): a heading, button, chip or fold of the mockup that the dock lacks in that state, or has in
// another order: Close as an icon alone, Autopilot with a 0 while it is off, a count or a group of another state,
// Retry and Stop this card in a closed fold where the mockup shows them; the field for a typed answer gone, renamed or
// away from Send; a line of the answer's receipt gone, added or in other words than the mockup's.
for (const [i, [name, dataOf]] of Object.entries(STATES).entries()) {
  test(`Needs You has each control of the approved mockup, in its order: ${name}`, async () => {
    const mock = inert(HTML('./needs-mockup.html')).window.document.querySelectorAll('.mk-dock')[i];
    const d = full(), { data } = d.panels.needs, [base] = data.cards.blocked, at = new Date().toISOString(), { blocked, answered } = dataOf(mock, at);
    const shown = { issue: Number(textOf(mock, '.mk-num').slice(1)), title: textOf(mock, 'h3') };
    for (const lists of [data.cards, data.entries]) for (const k of Object.keys(lists)) if (Array.isArray(lists[k])) lists[k] = [];
    Object.assign(data, { decisions: [], autopilot: { ...data.autopilot, on: false, handledToday: 0 } });
    if (blocked) data.cards.blocked = [{ ...base, ...shown, since: at, ...blocked }];
    if (answered) data.cards.answered = [{ repo: base.repo, card: base.card, ...shown, ...answered }];
    const dom = await load(`${HTML('../../dashboard/index.html')}?tab=live&view=active&dock=needs`, `window.DASH = ${JSON.stringify(d)};`);
    try {
      const dock = dom.window.document.getElementById('action-dock');
      for (const of of [(x) => x, seen]) {
        const page = items({ body: of(dock) });
        // The Board's own (Expand dock, each section's heading, Hold) stays: the issue keeps it.
        assert.deepEqual(compare(items({ body: of(mock) }), page).filter((l) => !l.startsWith('only in page: ')), [], JSON.stringify(page));
      }
      assert.deepEqual(fieldsOf(dock), fieldsOf(mock));
      if (answered) assert.deepEqual(receiptOf(dock), receiptOf(mock));
      const groups = [...dock.querySelectorAll('.dock-sec:not([hidden])')].map((x) => x.firstChild.textContent);
      assert.deepEqual(groups, [textOf(mock, 'header strong')]);
      assert.equal(textOf(dock, '.fm-item .issue'), textOf(mock, '.mk-num'));
    } finally { dom.window.close(); }
  });
}

// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, frames, full, settle } from './dashboard-view.helpers.mjs';
import { live, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Undo sends the selected ruling once and marks only that row after success across a refresh', async () => {
  const d = full(), part = d.panels.needs;
  const first = { id: 'r-20261214-090000-s-abc123', source: 'standing', utc: d.updatedAt, answer: 'hold 42' };
  const second = { ...first, id: 'r-20261214-090001-s-abc124', answer: 'release #43' };
  part.data.autopilot = { on: true, handledToday: 2, recentRulings: [first, second] };
  const w = live({ open: ['needs'] }, d);
  $(w, '#btn-autopilot-drawer').click();
  const buttons = () => [...w.document.querySelectorAll('#needs-autopilot .drow button')];
  const labels = () => buttons().map((b) => b.textContent);
  assert.deepEqual(labels(), ['Undo', 'Undo']);
  buttons()[1].click();
  assert.ok(buttons()[1].disabled);
  assert.deepEqual(labels(), ['Undo', 'Undoing']);
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  buttons()[1].click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'undo-auto', args: [second.id], repo: 'sample' } }]);
  assert.deepEqual(labels(), ['Undo', '✓ Undone']);
  assert.ok(buttons()[1].disabled);
  w.reply = { ok: false, status: 400, text: async () => 'Cannot undo this ruling' };
  buttons()[0].click();
  await settle();
  assert.equal(buttons()[0].disabled, false);
  assert.match(buttons()[0].parentElement.textContent, /Cannot undo this ruling/);
  // A panel refresh must keep the reason Undo is disabled when only the ruling write failed.
  w.reply = { ok: false, status: 500, text: async () => 'Released, ruling NOT logged' };
  buttons()[0].click();
  await settle();
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  assert.ok(buttons()[0].disabled);
  assert.equal(buttons()[0].parentElement.querySelector('[role="alert"]').textContent, 'Released, ruling NOT logged');
});

test('Standing rules keep applied saves across stale refreshes and log errors, but roll back a refusal', async () => {
  const d = full(), part = d.panels.needs;
  part.data.autopilot = { standing: ['review-retry', 'first-test-retry', 'asked-fix', 'fixed-block'] };
  d.panels.rules.data.standing = part.data.autopilot.standing;
  const w = live({ open: ['needs'], query: '?tab=rules&group=automation&dock=open' }, d);
  const at = Date.parse(d.updatedAt) + 1000;
  const headers = { get: (name) => name === 'X-Answered-At' ? String(at / 1000) : null };
  w.reply = { ok: true, status: 200, headers, text: async () => 'Applied' };
  // The feed skips unchanged panels. A new count forces a redraw with the old standing list.
  let handledToday = 0;
  const refresh = (updatedAt = d.updatedAt) => {
    part.data.autopilot.handledToday = ++handledToday;
    w.sources[0].emit('panel', { id: 'needs', part, updatedAt });
    frames(w);
    assert.ok($(w, '#needs-autopilot h3').textContent.endsWith(`(${handledToday})`));
  };
  $(w, '#btn-autopilot-drawer').click();
  const box = (label) => $(w, `#needs-autopilot input[aria-label="${label}"]`);
  const post = (kind, value) => ({ url: 'control', body: { action: 'standing', args: [kind, value], repo: 'sample' } });
  // Missing kinds left enabled rules greyed out and hid them entirely once switched off.
  for (const [label, kind, value, description] of [
    ['Requested fix', 'asked-fix', 'off', /files the fix you ask for/],
    ['Release check', 'release-check', 'on', /failed check in a release/],
    ['Fixed block', 'fixed-block', 'off', /landed fix/],
    ['Auto-retry review findings', 'review-retry', 'off', /review findings into follow-ups/],
    ['Review follow-up', 'review-followup', 'on', /card you approved/],
    ['Retry failed tests', 'first-test-retry', 'off', /first time tests block/],
    ['Close cards already on main', 'shut-on-main', 'on', /change is already on main/],
    ['Retry a failed push', 'push-retry', 'on', /once per commit/],
  ]) {
    assert.equal(box(label).disabled, false, kind);
    assert.match(box(label).parentElement.textContent, description);
    assert.equal(box(label).checked, value === 'off');
    box(label).click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [post(kind, value)]);
    refresh();
    assert.equal(box(label).checked, value === 'on');
  }
  const followup = 'Review follow-up';
  const shown = () => $(w, '#panel-rules-body [data-rule="standing-review-followup"] [aria-pressed="true"]').textContent;
  assert.equal(shown(), 'On');
  const label = 'Close cards already on main';
  w.reply = { ok: false, status: 400, text: async () => 'Cannot change this rule' };
  box(label).click();
  refresh();
  assert.ok(box(label).disabled);
  await settle();
  assert.deepEqual(w.posts, [post('shut-on-main', 'off')]);
  assert.ok(box(label).checked);
  assert.equal(box(label).disabled, false);
  assert.match(box(label).parentElement.textContent, /Cannot change this rule/);
  w.reply = { ok: false, status: 500, headers, text: async () => 'Applied; ruling NOT logged' };
  box(followup).click();
  await settle();
  assert.match(box(followup).parentElement.textContent, /ruling NOT logged/);
  assert.equal(box(followup).checked, false);
  refresh();
  assert.equal(box(followup).checked, false);
  assert.equal(shown(), 'Off');
  assert.ok(box(label).checked);
  refresh(new Date(at).toISOString());
  assert.equal(box(label).checked, false, 'a fresh snapshot takes precedence');
});

test('Autopilot dismisses both layers and refreshes an open drawer without keeping stale rulings', async () => {
  const d = full(), part = d.panels.needs, card = part.data.cards.blocked[0];
  card.triage = {
    safe: true, diag: 'Tests failed.', alwaysRule: { kind: 'first-test-retry' },
    recommended: { action: 'retry', args: [card.issue], label: 'Retry' },
  };
  const w = live({ open: ['needs'] }, d);
  const drawer = $(w, '.needs-autopilot-drawer'), bg = $(w, '#overlay-bg'), pilot = $(w, '#btn-autopilot-drawer');
  function visible(open) {
    assert.equal(drawer.hidden, !open);
    assert.equal(bg.hidden, !open);
    assert.equal(pilot.getAttribute('aria-expanded'), String(open));
  }
  visible(false);
  pilot.click();
  visible(true);
  const sections = () => [...drawer.querySelectorAll('section')];
  assert.equal(sections().length, 4);
  assert.equal(drawer.querySelector('.drow'), null);
  const close = drawer.querySelector('button');
  assert.equal(close.textContent, 'Close');
  close.click();
  visible(false);
  pilot.click();
  visible(true);
  key(w, 'Escape');
  visible(false);
  $(w, '.save-rule').click();
  await settle();
  visible(true);
  const update = () => w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  // A requested fix stays in memory but must leave the autonomous list empty.
  const requested = { source: 'standing', kind: 'asked-fix', utc: d.updatedAt, answer: 'Filed requested fix' };
  part.data.autopilot = { on: true, handledToday: 0, recentRulings: [requested] };
  update();
  assert.match(sections()[0].textContent, /Without Asking \(0\)Nothing handled autonomously today\./);
  assert.match(sections()[3].textContent, /Filed requested fix/);
  part.data.autopilot = { on: true, handledToday: 2, standing: ['first-test-retry', 'asked-fix'], reserved: ['Engine'],
    recentRulings: [{ source: 'standing', utc: d.updatedAt, answer: 'Retried #418' },
      { source: 'ask', question: 'Which route?', answer: 'Use `/new`' }] };
  update();
  visible(true);
  const [handled, rules, guards, memory] = sections();
  assert.match(handled.textContent, /Without Asking \(2\).*Retried #418/);
  assert.equal(handled.querySelector('time').textContent, w.DASH_APP.stamp(Date.parse(d.updatedAt)));
  assert.deepEqual([...rules.querySelectorAll('input:checked:enabled')].map(box => box.getAttribute('aria-label')),
    ['Requested fix', 'Retry failed tests']);
  // Locked rows used to leave the owner no way to edit the pack.
  assert.doesNotMatch(guards.textContent, /Locked/);
  assert.match(guards.textContent, /Questions mentioning these topics always wait for you\./);
  w.posts.length = 0;
  const at = Date.parse(d.updatedAt) + 1000;
  const headers = { get: name => name === 'X-Answered-At' ? String(at / 1000) : null };
  w.reply = { ok: true, status: 200, headers, text: async () => 'Applied' };
  guards.querySelector('[aria-label="Remove Engine"]').click();
  await settle();
  assert.match(guards.textContent, /No keywords/);
  const draft = guards.querySelector('input');
  draft.value = 'data loss';
  draft.focus();
  part.data.autopilot.handledToday++;
  update();
  frames(w);
  assert.equal(w.document.activeElement, draft);
  assert.match(sections()[2].textContent, /No keywords/);
  sections()[2].querySelector('form button').click();
  await settle();
  assert.ok(sections()[2].querySelector('[aria-label="Remove data loss"]'));
  assert.deepEqual(w.posts, [['remove', 'Engine'], ['add', 'data loss']].map(args =>
    ({ url: 'control', body: { action: 'reserved', args, repo: 'sample' } })));
  assert.match(memory.textContent, /Which route\?.*Use \/new/);
  delete part.data.autopilot;
  update();
  assert.equal(drawer.querySelector('.drow'), null);
  bg.click();
  visible(false);
});

// Bug it catches (#3790): viewing a non-steered project rendered the steered project's autopilot rules/rulings while
// posting standing, reserved, and undo-auto mutations to board.repo (cross-project write and HTTP 400 on Undo).
test('Autopilot drawer reads and mutates the viewed non-steered project and never leaks steered data', async () => {
  const mkMulti = (query) => {
    const d = full();
    const alphaRuling = { id: 'r-20261214-090000-s-alpha1', source: 'standing', utc: d.updatedAt, answer: 'hold 11' };
    const betaRuling = { id: 'r-20261214-090001-s-beta01', source: 'standing', utc: d.updatedAt, answer: 'release #22' };
    const alpha = { on: true, handledToday: 1, standing: ['first-test-retry'], reserved: ['alpha-only'], recentRulings: [alphaRuling] };
    const beta = { on: false, handledToday: 4, standing: ['push-retry'], reserved: ['beta-only'], recentRulings: [betaRuling] };
    d.panels.machine.data.repos = ['alpha', 'beta', 'gamma'];
    const baseBoard = d.panels.board.data;
    d.panels.board.data = {
      ...baseBoard, repo: 'alpha', repos: ['alpha', 'beta', 'gamma'],
      others: { beta: { ...baseBoard, repo: 'beta' }, gamma: { ...baseBoard, repo: 'gamma' } },
    };
    const baseRules = d.panels.rules.data;
    d.panels.rules.data = {
      ...baseRules, repo: 'alpha', repos: ['alpha', 'beta', 'gamma'], standing: alpha.standing,
      others: {
        beta: { ...baseRules, repo: 'beta', standing: beta.standing },
        gamma: { ...baseRules, repo: 'gamma', standing: [] },
      },
    };
    d.panels.needs.data.autopilot = alpha;
    d.panels.needs.data.byRepo = { alpha: { autopilot: alpha }, beta: { autopilot: beta } };
    return { w: live({ open: ['needs'], query }, d), d, alphaRuling, betaRuling };
  };

  // Both ?project=beta&repo=beta and ?repo=beta (without ?project=) must read and mutate beta.
  for (const query of ['?project=beta&repo=beta', '?repo=beta']) {
    const { w, d, betaRuling } = mkMulti(query);
    assert.equal($(w, '#btn-autopilot-drawer').textContent, 'Autopilot OFF · 4 · Rules', query);
    $(w, '#btn-autopilot-drawer').click();
    const drawer = $(w, '#needs-autopilot');
    assert.match(drawer.textContent, /Without Asking \(4\).*release #22/, query);
    assert.doesNotMatch(drawer.textContent, /hold 11|alpha-only/, query);
    assert.ok(drawer.querySelector('[aria-label="Remove beta-only"]'), query);
    const pushBox = drawer.querySelector('input[aria-label="Retry a failed push"]');
    assert.equal(pushBox.checked, true, query);
    assert.equal(drawer.querySelector('input[aria-label="Retry failed tests"]').checked, false, query);

    const headers = { get: (n) => n === 'X-Answered-At' ? String(Date.parse(d.updatedAt) / 1000 + 1) : null };
    w.reply = { ok: true, status: 200, headers, text: async () => 'Applied' };
    const undoBtn = [...drawer.querySelectorAll('.drow button')].find((b) => b.textContent === 'Undo');
    undoBtn.click();
    await settle();
    pushBox.click();
    await settle();
    drawer.querySelector('[aria-label="Remove beta-only"]').click();
    await settle();
    assert.deepEqual(w.posts, [
      { url: 'control', body: { action: 'undo-auto', args: [betaRuling.id], repo: 'beta' } },
      { url: 'control', body: { action: 'standing', args: ['push-retry', 'off'], repo: 'beta' } },
      { url: 'control', body: { action: 'reserved', args: ['remove', 'beta-only'], repo: 'beta' } },
    ], query);
  }

  // A project missing from byRepo must show unavailable instead of leaking alpha's rulings or rules.
  {
    const { w } = mkMulti('?project=gamma&repo=gamma');
    assert.equal($(w, '#btn-autopilot-drawer').textContent, 'Autopilot unavailable');
    $(w, '#btn-autopilot-drawer').click();
    const drawer = $(w, '#needs-autopilot');
    assert.doesNotMatch(drawer.textContent, /hold 11|alpha-only/);
    assert.equal(drawer.querySelector('.drow'), null);
  }

  // While board is still alpha (cut snapshot transition) and Scope is beta, mutations must stay disabled.
  {
    const d = full();
    const betaRuling = { id: 'r-20261214-090001-s-beta01', source: 'standing', utc: d.updatedAt, answer: 'release #22' };
    const alpha = { on: true, handledToday: 1, standing: ['first-test-retry'], reserved: ['alpha-only'], recentRulings: [] };
    const beta = { on: false, handledToday: 4, standing: ['push-retry'], reserved: ['beta-only'], recentRulings: [betaRuling] };
    d.panels.machine.data.repos = ['alpha', 'beta'];
    d.panels.board.data = { ...d.panels.board.data, repo: 'alpha', repos: ['alpha', 'beta'], others: {} };
    d.panels.rules.data = { ...d.panels.rules.data, repo: 'alpha', repos: ['alpha', 'beta'], standing: alpha.standing, others: {} };
    d.panels.needs.data.autopilot = alpha;
    d.panels.needs.data.byRepo = { alpha: { autopilot: alpha }, beta: { autopilot: beta } };
    const w = live({ open: ['needs'], query: '?project=beta&repo=beta' }, d);
    assert.equal($(w, '#btn-autopilot-drawer').textContent, 'Autopilot OFF · 4 · Rules');
    $(w, '#btn-autopilot-drawer').click();
    const drawer = $(w, '#needs-autopilot');
    assert.doesNotMatch(drawer.textContent, /hold 11|alpha-only/);
    assert.equal(drawer.querySelectorAll('.drow button').length, 0);
    assert.ok(drawer.querySelector('.keywords input').disabled);
    assert.ok(drawer.querySelector('[aria-label="Remove beta-only"]').disabled);
    assert.ok([...drawer.querySelectorAll('input[type="checkbox"]')].every((b) => b.disabled));
  }
});

// Bug it catches (E4): retrying a failed keyword Remove or failed Undo after a panel refresh invoked a stale
// origOnClick bound to the detached button, freezing the live Try again button with no progress label.
test('Autopilot Retry after Remove failure and Undo failure across refresh runs on the live button', async () => {
  const d = full(), part = d.panels.needs;
  const ruling = { id: 'r-20261214-090000-s-abc123', source: 'standing', utc: d.updatedAt, answer: 'hold 42' };
  part.data.autopilot = { on: true, handledToday: 1, standing: [], reserved: ['billing'], recentRulings: [ruling] };
  const w = live({ open: ['needs'] }, d);
  $(w, '#btn-autopilot-drawer').click();
  const drawer = $(w, '#needs-autopilot');
  const removeBtn = () => drawer.querySelector('[aria-label="Remove billing"]');
  w.reply = { ok: false, status: 409, text: async () => 'Busy' };
  removeBtn().click();
  await settle();
  assert.equal(removeBtn().textContent, 'Try again');
  let resolveRemove;
  w.reply = new Promise((r) => { resolveRemove = r; });
  const liveRemove = removeBtn();
  liveRemove.click();
  assert.equal(liveRemove.textContent, 'Removing');
  assert.ok(liveRemove.classList.contains('is-run'));
  resolveRemove({ ok: true, status: 200, text: async () => 'Removed' });
  await settle();

  const undoBtn = () => [...drawer.querySelectorAll('.drow button')].find((b) => b.dataset.focus?.includes(':undo:'));
  w.reply = { ok: false, status: 400, text: async () => 'Refused' };
  undoBtn().click();
  await settle();
  assert.equal(undoBtn().textContent, 'Try again');
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  let resolveUndo;
  w.reply = new Promise((r) => { resolveUndo = r; });
  const liveUndo = undoBtn();
  liveUndo.click();
  assert.equal(liveUndo.textContent, 'Undoing');
  assert.ok(liveUndo.classList.contains('is-run'));
  resolveUndo({ ok: true, status: 200, text: async () => 'Undone' });
  await settle();
  assert.equal(liveUndo.textContent, '✓ Undone');
});

// Bug it catches (#4653): connector-answered rulings dropped the answering user and `via <Provider>` badge
// in Needs You precedent lines and Autopilot ruling rows, or showed a badge when `via` was missing.
test('Needs You and Autopilot show connector user and via provider badge only when via is present', () => {
  const d = full(), part = d.panels.needs;
  const ask = {
    repo: 'sample', issue: 42, card: 'c3-42', question: 'Approve #42?', options: ['Yes', 'No'], since: d.updatedAt,
    triage: {
      diag: 'Choose a channel.',
      ruling: { utc: d.updatedAt, question: 'Approve #42?', answer: 'Yes', user: 'owner', via: 'Telegram' },
      recommended: { label: 'Approve', action: 'decide', args: ['c3-42', 1] },
    },
  };
  part.data.cards.asks = [ask];
  const blocked = part.data.cards.blocked[0];
  blocked.triage = {
    diag: 'Retry?',
    ruling: { utc: d.updatedAt, question: 'Retry #9?', answer: 'No', user: 'owner' },
    recommended: { label: 'Retry', action: 'retry', args: [blocked.issue] },
  };
  const recentRulings = [
    { id: 'r-20261231-090001-1-aaa111', source: 'standing', utc: d.updatedAt, question: 'Hold #11?', answer: 'hold 11', user: 'alice', via: 'Telegram' },
    { id: 'r-20261231-090002-1-bbb222', source: 'dashboard', utc: d.updatedAt, question: 'Which route?', answer: 'Use `/new`', user: 'bob', via: 'Slack' },
    { id: 'r-20261231-090003-1-ccc333', source: 'dashboard', utc: d.updatedAt, question: 'Keep patch?', answer: 'Rebuild', user: '@dev_owner', via: 'Discord' },
    { id: 'r-20261231-090004-1-ddd444', source: 'dashboard', utc: d.updatedAt, question: 'Deploy now?', answer: 'Wait', user: 'carol', via: 'iMessage' },
    { id: 'r-20261231-090005-1-eee555', source: 'dashboard', utc: d.updatedAt, question: 'No user?', answer: 'OK', via: 'Slack' },
    { id: 'r-20261231-090006-1-fff666', source: 'dashboard', utc: d.updatedAt, question: 'Plain click?', answer: 'Yes', user: 'owner' },
  ];
  part.data.autopilot = { on: true, handledToday: 1, standing: [], reserved: [], recentRulings };
  const w = live({ open: ['needs'], query: '?dock=open' }, d);

  // Needs You precedent rows: Telegram ruling shows user + badge; ruling without via shows neither.
  const askPrec = $(w, '[data-group="asks"] .precedent');
  assert.match(askPrec.textContent, /Answered by owner/);
  assert.equal(askPrec.querySelector('.chip.chip-info.ruling-via')?.textContent, 'via Telegram');
  const blockedPrec = $(w, '[data-group="blocked"] .precedent');
  assert.equal(blockedPrec.querySelector('.ruling-via'), null);
  assert.doesNotMatch(blockedPrec.textContent, /Answered by|via /);

  // Autopilot drawer: Handled Today + Recent Rulings rows show user + matching provider badge.
  $(w, '#btn-autopilot-drawer').click();
  const [handled, , , memory] = [...w.document.querySelectorAll('#needs-autopilot section')];
  const handledRow = handled.querySelector('.drow');
  assert.match(handledRow.textContent, /Answered by alice/);
  assert.equal(handledRow.querySelector('.chip.chip-info.ruling-via')?.textContent, 'via Telegram');
  assert.equal(handledRow.querySelector('time').textContent, w.DASH_APP.stamp(Date.parse(d.updatedAt)));

  const rows = [...memory.querySelectorAll('.drow')];
  assert.equal(rows.length, 6);
  for (const [i, who, badge] of [
    [0, 'Answered by alice', 'via Telegram'],
    [1, 'Answered by bob', 'via Slack'],
    [2, 'Answered by @dev_owner', 'via Discord'],
    [3, 'Answered by carol', 'via iMessage'],
  ]) {
    assert.ok(rows[i].textContent.includes(who), rows[i].textContent);
    assert.equal(rows[i].querySelector('.chip.chip-info.ruling-via')?.textContent, badge);
  }
  // Code spans stay rendered as <code>, not raw backticks.
  assert.equal(rows[1].querySelector('code')?.textContent, '/new');
  // Connector ruling without user shows provider badge without empty "Answered by".
  assert.doesNotMatch(rows[4].textContent, /Answered by/);
  assert.equal(rows[4].querySelector('.chip.chip-info.ruling-via')?.textContent, 'via Slack');
  // Ruling without via renders no provider badge and no "Answered by".
  assert.equal(rows[5].querySelector('.ruling-via'), null);
  assert.doesNotMatch(rows[5].textContent, /Answered by|via /);
});

// Bug it catches (F1): keywordChip called ACT_FEEDBACK.apply(remove, fbKey) before chips.append(chip),
// so adding another keyword (calling draw()) dropped .af-why beside Try again on the refused chip.
test('Autopilot refused keyword Remove keeps .af-why after adding another keyword redraws chips', async () => {
  const d = full(), part = d.panels.needs;
  part.data.autopilot = { on: true, handledToday: 0, standing: [], reserved: ['billing'], recentRulings: [] };
  const w = live({ open: ['needs'] }, d);
  $(w, '#btn-autopilot-drawer').click();
  const drawer = $(w, '#needs-autopilot');
  const removeBtn = () => drawer.querySelector('[aria-label="Remove billing"]');
  w.reply = { ok: false, status: 409, text: async () => 'Busy' };
  removeBtn().click();
  await settle();
  assert.equal(removeBtn().textContent, 'Try again');
  assert.equal(removeBtn().parentElement.querySelector(`.af-why[data-for-focus="${removeBtn().dataset.focus}"]`)?.textContent, 'Busy');

  const input = drawer.querySelector('.keywords input');
  input.value = 'security';
  w.reply = { ok: true, status: 200, text: async () => 'Added' };
  drawer.querySelector('.keywords form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await settle();
  await settle();
  assert.equal(removeBtn().textContent, 'Try again');
  assert.equal(removeBtn().parentElement.querySelector(`.af-why[data-for-focus="${removeBtn().dataset.focus}"]`)?.textContent, 'Busy');
});

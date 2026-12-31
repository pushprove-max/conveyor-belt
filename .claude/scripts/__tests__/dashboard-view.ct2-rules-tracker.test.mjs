// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for Rules -> Issue tracker (parts/rules-tracker.js, parts/rules-rows.js) and Telemetry -> Health
// (panels/health.js): provider picker, auto-detect banner, progressive forms & ADO presets, 4-point test checklist,
// schema-valid split file preview, non-admin read-only state, 2-click switch confirmation, active-cards block, and
// Health "Issue tracker (<provider>)" row with Configure navigation.
import assert from 'node:assert/strict';
import { cases, full, deliver, next, settle, act, rulesP, panel } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

function jsonRes(status, data) {
  return Promise.resolve({
    ok: status >= 200 && status < 300,
    status,
    text: () => Promise.resolve(JSON.stringify(data)),
    json: () => Promise.resolve(data),
  });
}

function mockTrackerFetch(w, handlers) {
  const calls = [];
  const orig = w.fetch;
  w.fetch = (url, opts = {}) => {
    const u = String(url);
    if (u.startsWith('/api/tracker/')) {
      const method = (opts.method || 'GET').toUpperCase();
      const body = opts.body ? JSON.parse(opts.body) : null;
      calls.push({ method, url: u, body });
      const key = `${method} ${u.split('?')[0]}`;
      if (handlers[key]) return handlers[key](u, body, opts);
      return jsonRes(404, { error: `unmocked ${key}` });
    }
    return orig ? orig(url, opts) : jsonRes(404, {});
  };
  return calls;
}

const baseConfig = (overrides = {}) => ({
  repo: 'sample',
  isAdmin: true,
  configured: false,
  tracker: { type: 'github' },
  authRefs: [{ ref: 'gitlab-corp', type: 'gitlab', method: 'token', token: '****9f3a' }],
  activeCards: 0,
  activeCardIds: [],
  detected: {
    provider: 'gitlab',
    host: 'gitlab.example.com',
    slug: 'team/sub/app',
    tracker: { type: 'gitlab', repo: 'team/sub/app' },
  },
  remoteUrl: 'https://gitlab.example.com/team/sub/app.git',
  ...overrides,
});

test('Global search finds a tracker provider from Lanes and opens the studio only on request', async () => {
  const w = v2({ query: '?tab=rules&view=lanes&repo=sample' });
  mockTrackerFetch(w, { 'GET /api/tracker/config': () => jsonRes(200, baseConfig()) });
  deliver(w, full());
  const find = act(w.document, 'rules-subnav-find');
  find.value = 'GitLab';
  find.dispatchEvent(new w.Event('input'));
  const result = act(rulesP(w), 'rules-find-tracker');
  const studio = () => rulesP(w).querySelector('[data-set="tracker"]');
  assert.equal(result.hidden, false);
  assert.equal(studio().hidden, true);
  result.click();
  await settle(); await settle();
  assert.equal(studio().hidden, false);
  assert.ok(act(studio(), 'tracker-pick-gitlab'));
});

// Bug caught: Issue tracker pill missing beside Queue & intake, or ?group=tracker failing to show provider picker and live preview without secrets.
test('Rules -> Issue tracker renders pill, loads config, switches provider forms, previews schema-valid JSON, and runs detect/test', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/detect': () => jsonRes(200, baseConfig().detected),
    'POST /api/tracker/test': () => jsonRes(200, {
      ok: true,
      type: 'gitlab',
      checks: [
        { name: 'auth', ok: true, detail: 'token valid' },
        { name: 'access', ok: true, detail: 'project readable' },
        { name: 'labels', ok: true, detail: 'labels ok' },
        { name: 'visibility', ok: true, detail: 'private' },
      ],
    }),
  });
  deliver(w, full());
  await settle(); await settle();

  const pills = Array.from(rulesP(w).querySelectorAll('.rules-index > .rules-index-item'), (b) => b.dataset.act);
  assert.equal(pills[0], 'rules-set-tracker', 'Issue tracker pill should sit first beside Queue & intake');
  assert.equal(pills[1], 'rules-set-queue', 'Queue & intake should follow Issue tracker pill');

  const section = rulesP(w).querySelector('[data-set="tracker"]');
  assert.ok(section && !section.hidden, 'tracker section should be visible for ?group=tracker');
  assert.equal(section.querySelectorAll('.tracker-prov-card').length, 6, 'all 6 providers must render');

  // Auto-detect pre-fills GitLab coordinates.
  act(section, 'tracker-detect').click();
  await settle(); await settle();
  assert.equal(act(section, 'tracker-repo').value, 'team/sub/app');

  // Switch to Azure DevOps and check process template preset + Markdown array schema compliance.
  act(section, 'tracker-pick-azure-devops').click();
  await settle();
  const adv = section.querySelector('details.tracker-adv');
  adv.open = true;
  adv.dispatchEvent(new w.Event('toggle'));
  const preset = act(section, 'tracker-ado-preset');
  preset.value = 'Scrum';
  preset.dispatchEvent(new w.Event('change'));
  await settle();
  const preview = JSON.parse(section.querySelector('.tracker-code-block').textContent);
  assert.equal(preview.tracker.type, 'azure-devops');
  assert.equal(preview.tracker.stateMap.open, 'New, Approved, Committed');
  assert.deepEqual(preview.tracker.markdownFields, ['System.Description']);

  // Enter token in local token store preview -> pack preview stays secret-free, auth tab never leaks raw token.
  act(section, 'tracker-auth-token').click();
  await settle();
  const tokInp = act(section, 'tracker-token-input');
  assert.equal(tokInp.tagName, 'INPUT', 'token input data-act must resolve to the INPUT, not the method button');
  const rawTok = 'azdo-secret-token-77ab';
  tokInp.value = rawTok;
  tokInp.dispatchEvent(new w.Event('input'));
  assert.ok(!section.querySelector('.tracker-code-block').textContent.includes(rawTok), 'pack preview must never contain raw token');
  act(section, 'tracker-code-auth').click();
  await settle();
  const authPreview = section.querySelector('.tracker-code-block').textContent;
  assert.ok(!authPreview.includes(rawTok), 'auth preview must not leak raw token');
  assert.ok(authPreview.includes('****'), 'auth preview should mask draft token');

  // Switch to Linear and verify Git Forge pairing toggle appears.
  act(section, 'tracker-pick-linear').click();
  await settle();
  assert.ok(section.querySelector('.tracker-forge-pair'), 'standalone tracker must show Git Forge pairing');

  // Test connection renders all 4 normalized checks.
  act(section, 'tracker-test').click();
  await settle(); await settle();
  const checkNames = Array.from(section.querySelectorAll('.tracker-test-item strong'), (el) => el.textContent);
  assert.deepEqual(checkNames, ['auth', 'access', 'labels', 'visibility']);
  assert.ok(calls.some((c) => c.method === 'POST' && c.url === '/api/tracker/detect'));
  assert.ok(calls.some((c) => c.method === 'POST' && c.url === '/api/tracker/test'));
});

// Bug caught: switching tracker.type saved on the first click without 2-click arming, or allowed switching while active cards run.
test('Rules -> Issue tracker enforces 2-click switch confirmation and disables switch while active cards run', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/config': (_u, body) => jsonRes(200, {
      ok: true,
      switched: true,
      tracker: body.tracker,
      heldIssues: 4,
      heldNote: null,
      authRefs: [],
    }),
  });
  deliver(w, full());
  await settle(); await settle();
  const section = () => rulesP(w).querySelector('[data-set="tracker"]');
  act(section(), 'tracker-pick-gitlab').click();
  await settle();
  // First click arms only, sends no POST.
  const save1 = act(section(), 'tracker-save');
  assert.match(save1.textContent, /Switch to GitLab/);
  save1.click();
  await settle();
  assert.equal(calls.filter((c) => c.method === 'POST').length, 0, 'first click must only arm switch');
  const save2 = act(section(), 'tracker-save');
  assert.equal(save2.dataset.armed, 'tracker-switch');
  save2.click();
  await settle(); await settle();
  const postCalls = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config');
  assert.equal(postCalls.length, 1, 'second click sends POST /api/tracker/config');
  assert.match(section().querySelector('.tracker-banner-ok').textContent, /Held 4 open issue/);

  // Active cards block: fresh view with 2 running cards disables switching and names running card IDs.
  const wBusy = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  let busyCount = 2;
  mockTrackerFetch(wBusy, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig(
      busyCount > 0 ? { activeCards: 2, activeCardIds: ['c-311', 'c-318'] } : { activeCards: 0, activeCardIds: [] },
    )),
  });
  const dBusy1 = full();
  dBusy1.panels.rules.data.building = 2;
  dBusy1.panels.rules.data.onBelt = [311, 318];
  deliver(wBusy, dBusy1);
  await settle(); await settle();
  const secBusy = () => rulesP(wBusy).querySelector('[data-set="tracker"]');
  act(secBusy(), 'tracker-pick-local').click();
  await settle();
  const saveBusy = act(secBusy(), 'tracker-save');
  assert.equal(saveBusy.disabled, true, 'switch button must be disabled while cards run');
  assert.match(saveBusy.textContent, /Blocked: 2 cards running/);
  assert.match(secBusy().querySelector('.tracker-save-note').textContent, /c-311, c-318/);

  // Bug caught (E6): activeCards stayed stale after running cards finished, keeping Save disabled until reload.
  busyCount = 0;
  const dBusy2 = full();
  dBusy2.panels.rules.data.building = 0;
  dBusy2.panels.rules.data.onBelt = [];
  next(wBusy, dBusy2);
  await settle(); await settle();
  const saveIdle = act(secBusy(), 'tracker-save');
  assert.equal(saveIdle.disabled, false, 'switch button must re-enable after refreshed snapshot shows no running cards');
  assert.match(saveIdle.textContent, /Switch to Local Markdown/);
});

// Bug caught (E7): choosing CLI sign-in left draft.authRef set so isDirty stayed false and Save stayed disabled.
test('Rules -> Issue tracker clears authRef when switching from token profile to CLI login', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      configured: true,
      tracker: { type: 'gitlab', repo: 'g/r', authRef: 'gitlab-corp' },
    })),
  });
  deliver(w, full());
  await settle(); await settle();
  const section = () => rulesP(w).querySelector('[data-set="tracker"]');
  assert.equal(act(section(), 'tracker-save').disabled, true, 'initial saved config should be clean');
  act(section(), 'tracker-auth-cli').click();
  await settle();
  const preview = JSON.parse(section().querySelector('.tracker-code-block').textContent);
  assert.equal('authRef' in preview.tracker, false, 'CLI sign-in must clear authRef from pack preview');
  assert.equal(act(section(), 'tracker-save').disabled, false, 'clearing authRef must mark form dirty and enable Save');
});

// Bug caught: non-admin members seeing token inputs, save buttons, or auth profile delete controls.
test('Rules -> Issue tracker renders read-only view for non-admin users', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      isAdmin: false,
      configured: true,
      tracker: { type: 'gitlab', repo: 'team/app', authRef: 'gitlab-corp' },
    })),
  });
  deliver(w, full());
  await settle(); await settle();
  const section = rulesP(w).querySelector('[data-set="tracker"]');
  assert.equal(section.querySelector('input[type="password"]'), null, 'non-admin must not see token input');
  assert.equal(section.querySelector('[data-act="tracker-save"]'), null, 'non-admin must not see save button');
  assert.equal(section.querySelector('[data-act="tracker-test"]'), null, 'non-admin must not see test button');
  assert.equal(section.querySelector('[data-act^="tracker-auth-remove-"]'), null, 'non-admin must not see auth remove button');
  assert.match(section.querySelector('.tracker-readonly').textContent, /\*\*\*\*9f3a/);
});

// Bug caught: Health still rendering hardcoded "GitHub" row without provider name, status, or Configure button to Rules -> Issue tracker.
test('Health renders Issue tracker (<provider>) per project and Configure jumps to Rules -> Issue tracker', async () => {
  const d = full();
  d.panels.health.data.records = [
    {
      ...d.panels.health.data.records[0],
      repo: 'billing',
      trackerType: 'azure-devops',
      trackerHealth: { type: 'azure-devops', ok: false, reached: false, why: 'PAT expired', readAt: '1' },
    },
    {
      ...d.panels.health.data.records[0],
      repo: 'notes',
      trackerType: 'local',
      trackerHealth: { type: 'local', ok: true, reached: true, why: null, readAt: '1' },
    },
    {
      ...d.panels.health.data.records[0],
      repo: 'api',
      trackerType: 'github',
      trackerHealth: { type: 'github', ok: true, reached: true, why: null, readAt: '1', rateLimit: { remaining: 4200, limit: 5000 } },
    },
  ];
  const w = v2({ tab: 'overview', open: ['health'] });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({ repo: 'billing', tracker: { type: 'azure-devops' } })),
  });
  deliver(w, d);
  w.history.replaceState(null, '', '?tab=overview&view=health');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();

  const hEl = panel(w, 'health');
  assert.match(hEl.textContent, /Issue tracker \(Azure DevOps\)/);
  assert.match(hEl.textContent, /PAT expired/);
  assert.match(hEl.textContent, /Issue tracker \(Local Markdown\)/);
  assert.match(hEl.textContent, /Offline/);
  assert.match(hEl.textContent, /4200\/5000 API pts left/);

  const cfg = hEl.querySelector('[data-act="tracker-configure-billing"]');
  assert.ok(cfg, 'Health row missing Configure button');
  cfg.click();
  await settle();
  const params = new URLSearchParams(w.location.search);
  assert.equal(params.get('tab'), 'rules');
  assert.equal(params.get('repo'), 'billing');
});

// Bug caught: tracker actions used legacy progress strings or lost entered token/reason on save failure.
test('Rules -> Issue tracker uses shared feedback, retains token on failure without leaking it, and toasts removed auth profile', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  let resolveTest, resolveSave;
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      authRefs: [{ ref: 'gitlab-corp', type: 'gitlab', method: 'token', token: '****9f3a' }],
    })),
    'POST /api/tracker/detect': () => jsonRes(200, baseConfig().detected),
    'POST /api/tracker/test': () => new Promise((res) => { resolveTest = () => res(jsonRes(200, { ok: true, checks: [] })); }),
    'POST /api/tracker/config': () => new Promise((res) => { resolveSave = () => res(jsonRes(500, { error: 'Config write refused.' })); }),
    'DELETE /api/tracker/auth': () => jsonRes(200, { ok: true, authRefs: [] }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');

  // Test connection shows Testing without legacy Running tracker test… line.
  act(sec(), 'tracker-test').click();
  assert.equal(act(sec(), 'tracker-test').textContent, 'Testing');
  assert.doesNotMatch(sec().querySelector('.tracker-ts').textContent, /Running tracker test/);
  resolveTest();
  await settle(); await settle();
  assert.match(act(sec(), 'tracker-test').textContent, /Tested/);

  // Save failure retains entered token and shows Try again + reason with no token in feedback or toast.
  act(sec(), 'tracker-auth-token').click();
  await settle();
  const secret = 'ghp-secret-never-leak-99';
  act(sec(), 'tracker-token-input').value = secret;
  act(sec(), 'tracker-token-input').dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-save').click();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Saving');
  resolveSave();
  await settle(); await settle();
  assert.equal(act(sec(), 'tracker-token-input').value, secret);
  assert.equal(act(sec(), 'tracker-save').textContent, 'Try again');
  assert.match(act(sec(), 'tracker-save').parentElement.querySelector('.af-why').textContent, /Config write refused\./);
  assert.ok(!JSON.stringify(w.ACT_FEEDBACK.stateOf('tracker:sample:save')).includes(secret));

  // Removing unused auth profile shows Removed toast once row disappears.
  act(sec(), 'tracker-auth-remove-gitlab-corp').click();
  await settle(); await settle();
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast'));
  assert.ok(toasts.some((t) => /Removed/.test(t.textContent) && /gitlab-corp/.test(t.textContent)));
});

// Bug caught: E2 — detect and Use detected settings kept failed save state and bypassed 2-click switch confirmation.
test('Rules -> Issue tracker detect and Use detected settings clear failed save before provider switch', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/detect': () => jsonRes(200, baseConfig().detected),
    'POST /api/tracker/config': () => jsonRes(500, { error: 'Save failed.' }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');

  const failGithubSave = async () => {
    act(sec(), 'tracker-repo').value = 'team/app';
    act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
    act(sec(), 'tracker-save').click();
    await settle(); await settle();
    assert.equal(act(sec(), 'tracker-save').textContent, 'Try again');
  };

  await failGithubSave();
  const savesBeforeApply = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config').length;
  act(sec(), 'tracker-apply-detect').click();
  await settle();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Switch to GitLab…');
  act(sec(), 'tracker-save').click();
  await settle();
  assert.equal(act(sec(), 'tracker-save').dataset.armed, 'tracker-switch');
  assert.equal(calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config').length, savesBeforeApply);

  act(sec(), 'tracker-discard').click();
  await settle();
  await failGithubSave();
  const savesBeforeDetect = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config').length;
  act(sec(), 'tracker-detect').click();
  await settle(); await settle();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Switch to GitLab…');
  act(sec(), 'tracker-save').click();
  await settle();
  assert.equal(act(sec(), 'tracker-save').dataset.armed, 'tracker-switch');
  assert.equal(calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config').length, savesBeforeDetect);
});

// Bug caught: E4 — syncSaveBar re-enabled a dead Try again Save button when token was cleared or edit was reverted.
test('Rules -> Issue tracker disables Save and clears failed feedback when token is cleared or edit is reverted', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/config': () => jsonRes(500, { error: 'Save refused.' }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');

  act(sec(), 'tracker-auth-token').click();
  await settle();
  const tok = act(sec(), 'tracker-token-input');
  tok.value = 'tok-temp';
  tok.dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-save').click();
  await settle(); await settle();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Try again');

  tok.value = '';
  tok.dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-save').disabled, true);
  assert.equal(act(sec(), 'tracker-save').textContent, 'Save tracker settings');
  assert.equal(act(sec(), 'tracker-save').parentElement.querySelector('.af-why'), null);

  act(sec(), 'tracker-auth-cli').click();
  await settle();
  act(sec(), 'tracker-repo').value = 'team/tmp';
  act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-save').click();
  await settle(); await settle();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Try again');

  act(sec(), 'tracker-repo').value = '';
  act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-save').disabled, true);
  assert.equal(act(sec(), 'tracker-save').textContent, 'Save tracker settings');
  assert.equal(act(sec(), 'tracker-save').parentElement.querySelector('.af-why'), null);
});

// Bug caught: E8 — syncSaveBar cleared ACT_FEEDBACK after setting button state, restoring Confirm switch label on edit after a switch and keeping blocked switch state clean after a 409 failure.
test('Rules -> Issue tracker keeps Save label after post-switch edit and keeps blocked switch disabled after 409 failure', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/config': () => jsonRes(200, { ok: true, switched: true, tracker: { type: 'gitlab', project: 'team/app', host: 'https://gitlab.com' } }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');

  act(sec(), 'tracker-pick-gitlab').click();
  await settle();
  act(sec(), 'tracker-repo').value = 'team/app';
  act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-save').click();
  await settle();
  assert.equal(act(sec(), 'tracker-save').textContent, 'Confirm switch to GitLab (holds existing issues)');
  act(sec(), 'tracker-save').click();
  await settle(); await settle();
  assert.match(act(sec(), 'tracker-save').textContent, /Switched/);

  act(sec(), 'tracker-repo').value = 'team/app-2';
  act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-save').textContent, 'Save tracker settings');
  assert.equal(act(sec(), 'tracker-save').disabled, false);

  const w2 = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w2, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({ activeCards: 0, activeCardIds: [] })),
    'POST /api/tracker/config': () => jsonRes(409, { error: 'Cards running.', activeCardIds: ['c-1'] }),
  });
  deliver(w2, full());
  await settle(); await settle();
  const sec2 = () => rulesP(w2).querySelector('[data-set="tracker"]');
  act(sec2(), 'tracker-pick-gitlab').click();
  await settle();
  act(sec2(), 'tracker-repo').value = 'team/app';
  act(sec2(), 'tracker-repo').dispatchEvent(new w2.Event('input'));
  act(sec2(), 'tracker-save').click();
  await settle();
  act(sec2(), 'tracker-save').click();
  await settle(); await settle();
  assert.equal(act(sec2(), 'tracker-save').disabled, true);
  assert.equal(act(sec2(), 'tracker-save').textContent, 'Blocked: 1 card running');
});

// Bug caught: F3 — editing a connection field, switching auth method, changing provider, discarding, auto-detecting, or applying detected settings left a stale failed Test connection state on non-Jira providers.
test('Rules -> Issue tracker clears failed Test connection feedback on field edits, auth switch, provider switch, discard, detect, and apply', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/test': () => jsonRes(500, { error: 'GitHub auth failed.' }),
    'POST /api/tracker/detect': () => jsonRes(200, baseConfig().detected),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  const failTest = async () => {
    act(sec(), 'tracker-test').click();
    await settle(); await settle();
    assert.equal(act(sec(), 'tracker-test').textContent, 'Try again');
    assert.match(act(sec(), 'tracker-test').parentElement.querySelector('.af-why').textContent, /GitHub auth failed\./);
    assert.equal(w.ACT_FEEDBACK.isActive('tracker:sample:test'), true);
  };
  const assertCleared = (step) => {
    assert.equal(w.ACT_FEEDBACK.isActive('tracker:sample:test'), false, `${step} must clear tracker:sample:test`);
    assert.equal(act(sec(), 'tracker-test').textContent, 'Test connection', `${step} must reset Test connection label`);
    assert.equal(act(sec(), 'tracker-test').parentElement.querySelector('.af-why'), null, `${step} must remove old error`);
  };

  // Editing a GitHub connection field clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-repo').value = 'owner/other';
  act(sec(), 'tracker-repo').dispatchEvent(new w.Event('input'));
  assertCleared('editing tracker-repo');

  // Switching auth method on Rules -> Issue tracker clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-auth-env').click();
  await settle();
  assertCleared('switching auth method');

  // Switching provider to Local Markdown clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-pick-local').click();
  await settle();
  assertCleared('switching to Local Markdown');

  // Switching storage mode on Local Markdown clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-storage-repo').click();
  await settle();
  assertCleared('switching local storage mode');

  // Discard clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-discard').click();
  await settle();
  assertCleared('Discard');

  // Use detected settings clears failed Test connection.
  await failTest();
  act(sec(), 'tracker-apply-detect').click();
  await settle();
  assertCleared('Use detected settings');

  // Auto-detect clears failed Test connection.
  act(sec(), 'tracker-discard').click();
  await settle();
  await failTest();
  act(sec(), 'tracker-detect').click();
  await settle(); await settle();
  assertCleared('Auto-detect');
});

// Bug caught: E1 — switching Git Forge pairing left stale failed Test connection feedback, and tracker-ado-preset / tracker-jira-forge redrew before syncLive cleared test results from the live DOM.
test('Rules -> Issue tracker clears Test connection state on Git Forge pairing, ADO preset, and Jira forge changes', async () => {
  let testMode = 'fail';
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/test': () => testMode === 'fail'
      ? jsonRes(500, { error: 'Tracker auth failed.' })
      : jsonRes(200, { ok: true, checks: [{ name: 'auth', ok: true, detail: 'Signed in' }, { name: 'access', ok: true, detail: 'Project readable' }] }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  const runFail = async (step) => {
    testMode = 'fail';
    act(sec(), 'tracker-test').click();
    await settle(); await settle();
    assert.equal(act(sec(), 'tracker-test').textContent, 'Try again', `${step}: expected Try again`);
    assert.match(act(sec(), 'tracker-test').parentElement.querySelector('.af-why').textContent, /Tracker auth failed\./);
  };
  const runChecksOk = async (step) => {
    testMode = 'ok';
    act(sec(), 'tracker-test').click();
    await settle(); await settle();
    assert.ok(sec().querySelector('.tracker-test-list'), `${step}: expected .tracker-test-list`);
    assert.notEqual(sec().querySelector('.tracker-ts').textContent, 'Not checked yet', `${step}: expected timestamp`);
  };
  const assertClean = (step) => {
    assert.equal(w.ACT_FEEDBACK.isActive('tracker:sample:test'), false, `${step} must clear tracker:sample:test`);
    assert.equal(act(sec(), 'tracker-test').textContent, 'Test connection', `${step} must reset Test connection label`);
    assert.equal(act(sec(), 'tracker-test').parentElement.querySelector('.af-why'), null, `${step} must remove old error`);
    assert.equal(sec().querySelector('.tracker-test-list'), null, `${step} must remove .tracker-test-list`);
    assert.equal(sec().querySelector('[data-act="tracker-jira-summary"]'), null, `${step} must remove .tracker-jira-summary`);
    assert.equal(sec().querySelector('.tracker-ts').textContent, 'Not checked yet', `${step} must reset timestamp`);
  };

  // Linear: switching Git Forge pairing to Plain Git push only (Main) clears failed Test connection.
  act(sec(), 'tracker-pick-linear').click();
  await settle();
  await runFail('Linear');
  act(sec(), 'tracker-forge-none').click();
  await settle();
  assertClean('Linear tracker-forge-none');

  // Local Markdown: switching Git Forge pairing to Auto from git remote clears failed Test connection.
  act(sec(), 'tracker-pick-local').click();
  await settle();
  await runFail('Local');
  act(sec(), 'tracker-forge-auto').click();
  await settle();
  assertClean('Local tracker-forge-auto');

  // Azure DevOps: changing Process template preset clears live .tracker-test-list and timestamp.
  act(sec(), 'tracker-pick-azure-devops').click();
  await settle();
  await runChecksOk('ADO');
  const adv = sec().querySelector('details.tracker-adv');
  adv.open = true;
  adv.dispatchEvent(new w.Event('toggle'));
  const preset = act(sec(), 'tracker-ado-preset');
  preset.value = 'Scrum';
  preset.dispatchEvent(new w.Event('change'));
  await settle();
  assertClean('ADO tracker-ado-preset');

  // Jira: changing Paired Git forge clears live .tracker-jira-summary, .tracker-test-list, and timestamp.
  act(sec(), 'tracker-pick-jira').click();
  await settle();
  await runChecksOk('Jira');
  assert.ok(sec().querySelector('[data-act="tracker-jira-summary"]'), 'Jira: expected summary banner');
  const jiraForge = act(sec(), 'tracker-jira-forge');
  jiraForge.value = 'none';
  jiraForge.dispatchEvent(new w.Event('change'));
  await settle();
  assertClean('Jira tracker-jira-forge');
});

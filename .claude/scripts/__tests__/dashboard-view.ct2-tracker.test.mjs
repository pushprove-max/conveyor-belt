// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for Jira configuration and connection testing in Rules -> Issue tracker
// (parts/rules-tracker.js, parts/rules-tracker-pack.js): provider selection, Cloud vs Server/DC
// Email visibility & auth.user payload, JQL scope helper & validation errors, connection test
// matching issue count & label space warning, 2-click Save with active-card 409 guard, and
// non-admin read-only masking.
import assert from 'node:assert/strict';
import { cases, full, deliver, settle, advance, act, rulesP, panel, trackOf } from './dashboard-view.helpers.mjs';
import { v2, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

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
  authRefs: [],
  activeCards: 0,
  activeCardIds: [],
  detected: null,
  remoteUrl: 'https://github.com/example/sample.git',
  ...overrides,
});

// Bug caught: Jira provider missing or Cloud/Server toggle failing to show/hide Email and control auth.user in test payload and preview.
test('Rules -> Issue tracker selects Jira, toggles Cloud vs Server/DC Email visibility, and sends user only for Cloud', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/test': (_u, body) => jsonRes(200, {
      ok: true,
      type: 'jira',
      checks: [
        { name: 'auth', ok: true, detail: `authenticated on ${body.tracker.host}` },
        { name: 'access', ok: true, detail: `project ${body.tracker.project}; 14 open issues match` },
        { name: 'labels', ok: true, detail: 'warning: pack label(s) contain spaces (disallowed by Jira): needs review' },
        { name: 'visibility', ok: true, detail: 'private' },
      ],
    }),
  });
  deliver(w, full());
  await settle(); await settle();

  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  act(sec(), 'tracker-pick-jira').click();
  await settle();

  const jiraCard = act(sec(), 'tracker-pick-jira');
  assert.equal(jiraCard.getAttribute('aria-checked'), 'true');
  assert.equal(jiraCard.querySelector('.tracker-prov-icon').textContent, 'JR');
  assert.ok(sec().querySelector('.tracker-forge-pair'), 'Jira standalone tracker must show Git Forge pairing');

  // Cloud (v3) is default: Email input is visible.
  assert.equal(act(sec(), 'tracker-jira-deploy-cloud').getAttribute('aria-pressed'), 'true');
  const emailEl = act(sec(), 'tracker-jira-email');
  assert.ok(emailEl && emailEl.tagName === 'INPUT', 'Cloud mode must show Email input');

  act(sec(), 'tracker-host').value = 'https://example.atlassian.net';
  act(sec(), 'tracker-host').dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-project').value = 'CHK';
  act(sec(), 'tracker-project').dispatchEvent(new w.Event('input'));
  emailEl.value = 'dev@example.com';
  emailEl.dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-queue-filter').value = 'labels = "conveyor"';
  act(sec(), 'tracker-queue-filter').dispatchEvent(new w.Event('input'));

  // Inline JQL scope helper wraps with project = "CHK".
  assert.match(sec().querySelector('.tracker-jql-scope').textContent, /project = "CHK" AND \(labels = "conveyor"\)/);

  // Token preview keeps .conveyor/project.json secret-free and includes user in auth preview.
  act(sec(), 'tracker-auth-token').click();
  await settle();
  const tokInp = act(sec(), 'tracker-token-input');
  const rawTok = 'jira-cloud-secret-9999';
  tokInp.value = rawTok;
  tokInp.dispatchEvent(new w.Event('input'));
  const packJson = JSON.parse(sec().querySelector('.tracker-code-block').textContent);
  assert.equal(packJson.tracker.type, 'jira');
  assert.equal(packJson.tracker.project, 'CHK');
  assert.equal(packJson.tracker.queueFilter, 'labels = "conveyor"');
  assert.equal(packJson.tracker.forge, 'auto');
  assert.ok(!JSON.stringify(packJson).includes(rawTok), 'pack preview must not leak token');

  act(sec(), 'tracker-code-auth').click();
  await settle();
  const authPreview = sec().querySelector('.tracker-code-block').textContent;
  assert.match(authPreview, /"user": "dev@example\.com"/);
  assert.ok(!authPreview.includes(rawTok), 'auth preview must mask token');

  // Test connection surfaces matching issue count and warns about space-containing pack label.
  act(sec(), 'tracker-test').click();
  await settle(); await settle();
  const testCallCloud = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/test').at(-1);
  assert.equal(testCallCloud.body.auth.user, 'dev@example.com');
  assert.match(act(sec(), 'tracker-jira-summary').textContent, /14 open issues match/);
  assert.match(act(sec(), 'tracker-jira-summary').className, /tracker-banner-warn/);
  const labelRow = Array.from(sec().querySelectorAll('.tracker-test-item')).find((el) => el.querySelector('strong').textContent === 'labels');
  assert.equal(labelRow.querySelector('.chip').textContent, 'Warn');

  // Toggle to Server / Data Center (v2): clears stale test result, hides Email, warns on *.atlassian.net, omits auth.user.
  act(sec(), 'tracker-jira-deploy-server').click();
  await settle();
  assert.equal(sec().querySelector('[data-act="tracker-jira-email"]'), null, 'Server/DC mode must hide Email input');
  assert.equal(sec().querySelector('[data-act="tracker-jira-summary"]'), null, 'deployment switch must clear stale test result');
  assert.equal(act(sec(), 'tracker-jira-host-warn').hidden, false, 'atlassian.net with Server/DC must warn user');

  act(sec(), 'tracker-host').value = 'https://jira.example.com';
  act(sec(), 'tracker-host').dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-jira-host-warn').hidden, true);
  act(sec(), 'tracker-test').click();
  await settle(); await settle();
  const testCallServer = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/test').at(-1);
  assert.equal('user' in testCallServer.body.auth, false, 'Server/DC auth payload must omit user');
});

// Bug caught: invalid JQL (ORDER BY, unbalanced parens, unclosed quote) saved silently or failed to show inline error and server error.
test('Rules -> Issue tracker surfaces invalid JQL syntax errors inline and from Test connection', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/test': () => jsonRes(200, {
      ok: false,
      type: 'jira',
      checks: [
        { name: 'auth', ok: false, detail: 'invalid tracker.queueFilter: ORDER BY is not allowed in JQL clause' },
        { name: 'access', ok: false, detail: 'skipped until authenticated' },
        { name: 'labels', ok: false, detail: 'skipped until authenticated' },
        { name: 'visibility', ok: false, detail: 'fail-closed to public until verified' },
      ],
    }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  act(sec(), 'tracker-pick-jira').click();
  await settle();

  const qf = act(sec(), 'tracker-queue-filter');
  const errEl = () => act(sec(), 'tracker-jql-error');

  qf.value = 'labels = "conveyor" ORDER BY created DESC';
  qf.dispatchEvent(new w.Event('input'));
  assert.equal(errEl().hidden, false);
  assert.match(errEl().textContent, /ORDER BY/);
  assert.equal(act(sec(), 'tracker-save').disabled, true, 'invalid JQL must disable Save');

  // Test connection still surfaces backend validation message in the summary banner.
  act(sec(), 'tracker-test').click();
  await settle(); await settle();
  assert.match(act(sec(), 'tracker-jira-summary').textContent, /ORDER BY is not allowed/);

  qf.value = 'priority in (High, Highest';
  qf.dispatchEvent(new w.Event('input'));
  assert.equal(errEl().hidden, false);
  assert.match(errEl().textContent, /unbalanced parentheses/i);
  assert.equal(act(sec(), 'tracker-save').disabled, true);

  qf.value = 'labels = "unclosed';
  qf.dispatchEvent(new w.Event('input'));
  assert.equal(errEl().hidden, false);
  assert.match(errEl().textContent, /unclosed string quote/i);

  // Saved numeric filter ID clears the error and shows filter = <id> scope.
  qf.value = '1024';
  qf.dispatchEvent(new w.Event('input'));
  assert.equal(errEl().hidden, true);
  assert.match(sec().querySelector('.tracker-jql-scope').textContent, /filter = 1024/);
  assert.equal(act(sec(), 'tracker-save').disabled, false);
});

// Bug caught: switching to Jira skipped 2-click confirm or left Save enabled after 409 active-cards response.
test('Rules -> Issue tracker enforces 2-click Save confirmation and 409 active-card guard for Jira', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  let shouldConflict = false;
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/config': (_u, body) => (shouldConflict
      ? jsonRes(409, { error: 'Cards running.', activeCardIds: ['c-42'] })
      : jsonRes(200, { ok: true, switched: true, tracker: body.tracker, heldIssues: 7, authRefs: [] })),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  act(sec(), 'tracker-pick-jira').click();
  await settle();
  act(sec(), 'tracker-host').value = 'https://example.atlassian.net';
  act(sec(), 'tracker-host').dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-project').value = 'CHK';
  act(sec(), 'tracker-project').dispatchEvent(new w.Event('input'));

  // First click arms switch only.
  act(sec(), 'tracker-save').click();
  await settle();
  assert.equal(calls.filter((c) => c.method === 'POST').length, 0);
  assert.equal(act(sec(), 'tracker-save').dataset.armed, 'tracker-switch');
  assert.match(act(sec(), 'tracker-save').textContent, /Confirm switch to Jira/);

  // Second click posts switch and holds open issues.
  act(sec(), 'tracker-save').click();
  await settle(); await settle();
  const posts = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config');
  assert.equal(posts.length, 1);
  assert.equal(posts[0].body.tracker.type, 'jira');
  assert.match(sec().querySelector('.tracker-banner-ok').textContent, /Held 7 open issue/);

  // Fresh 409 conflict case blocks switching and disables Save.
  shouldConflict = true;
  const w2 = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w2, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/config': () => jsonRes(409, { error: 'Cards running.', activeCardIds: ['c-42'] }),
  });
  deliver(w2, full());
  await settle(); await settle();
  const sec2 = () => rulesP(w2).querySelector('[data-set="tracker"]');
  act(sec2(), 'tracker-pick-jira').click();
  await settle();
  act(sec2(), 'tracker-host').value = 'https://jira.example.com';
  act(sec2(), 'tracker-host').dispatchEvent(new w2.Event('input'));
  act(sec2(), 'tracker-project').value = 'OPS';
  act(sec2(), 'tracker-project').dispatchEvent(new w2.Event('input'));
  act(sec2(), 'tracker-save').click();
  await settle();
  act(sec2(), 'tracker-save').click();
  await settle(); await settle();
  assert.equal(act(sec2(), 'tracker-save').disabled, true);
  assert.equal(act(sec2(), 'tracker-save').textContent, 'Blocked: 1 card running');
  assert.match(sec2().querySelector('.tracker-save-note').textContent, /c-42/);
});

// Bug caught: non-admin viewers saw editable Jira fields, token inputs, or Save/Test/Remove controls.
test('Rules -> Issue tracker renders read-only masked Jira view for non-admin users', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      isAdmin: false,
      configured: true,
      tracker: { type: 'jira', host: 'https://example.atlassian.net', project: 'CHK', queueFilter: 'labels = "conveyor"', forge: 'auto', authRef: 'jira-main' },
      authRefs: [{ ref: 'jira-main', type: 'jira', method: 'token', host: 'https://example.atlassian.net', user: 'dev@example.com', token: '****77ab' }],
    })),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = rulesP(w).querySelector('[data-set="tracker"]');
  assert.equal(sec.querySelector('input[type="password"]'), null, 'non-admin must not see token input');
  assert.equal(sec.querySelector('[data-act="tracker-save"]'), null, 'non-admin must not see save button');
  assert.equal(sec.querySelector('[data-act="tracker-test"]'), null, 'non-admin must not see test button');
  assert.equal(sec.querySelector('[data-act^="tracker-auth-remove-"]'), null, 'non-admin must not see remove button');
  assert.equal(act(sec, 'tracker-jira-deploy-cloud').disabled, true);
  assert.equal(act(sec, 'tracker-jira-deploy-server').disabled, true);
  assert.equal(act(sec, 'tracker-host').disabled, true);
  assert.equal(act(sec, 'tracker-project').disabled, true);
  assert.equal(act(sec, 'tracker-jira-email').disabled, true);
  assert.equal(act(sec, 'tracker-queue-filter').disabled, true);
  assert.match(sec.querySelector('.tracker-readonly').textContent, /\*\*\*\*77ab/);
  assert.match(sec.querySelector('.tracker-readonly').textContent, /dev@example\.com/);
});

// Bug caught (E1): editing Jira Cloud email or switching Cloud vs Server/DC on a saved token profile left Save enabled and sent stale auth on Test/Save.
test('Rules -> Issue tracker requires token re-entry when Jira email or deployment changes on a saved token profile', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  const calls = mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      configured: true,
      tracker: { type: 'jira', host: 'https://example.atlassian.net', project: 'CHK', forge: 'auto', authRef: 'jira-main' },
      authRefs: [{ ref: 'jira-main', type: 'jira', method: 'token', host: 'https://example.atlassian.net', user: 'old@example.com', token: '****99aa' }],
    })),
    'POST /api/tracker/test': () => jsonRes(200, { ok: true, type: 'jira', checks: [{ name: 'auth', ok: true, detail: 'ok' }] }),
    'POST /api/tracker/config': (_u, body) => jsonRes(200, { ok: true, switched: false, tracker: body.tracker, authRefs: [{ ref: 'jira-main', type: 'jira', method: 'token', host: body.tracker.host, ...(body.auth?.user ? { user: body.auth.user } : {}), token: '****88bb' }] }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  assert.equal(act(sec(), 'tracker-save').disabled, true, 'saved Jira profile starts clean');

  // Change Cloud email without re-entering token -> Save disabled, Test blocked with error (no stale request).
  const email = act(sec(), 'tracker-jira-email');
  email.value = 'new@example.com';
  email.dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-save').disabled, true, 'changing email without token must disable Save');
  assert.match(sec().querySelector('.tracker-save-note').textContent, /Re-enter your token/i);
  act(sec(), 'tracker-test').click();
  await settle();
  assert.equal(calls.filter((c) => c.url === '/api/tracker/test').length, 0, 'Test must not send stale saved profile');
  assert.match(sec().querySelector('.tracker-test-box .tracker-banner-bad').textContent, /Re-enter your token/i);

  // Re-enter token -> Save enables and sends auth.user.
  const tok = act(sec(), 'tracker-token-input');
  tok.value = 'new-jira-token-88bb';
  tok.dispatchEvent(new w.Event('input'));
  assert.equal(act(sec(), 'tracker-save').disabled, false);
  act(sec(), 'tracker-save').click();
  await settle(); await settle();
  const saveCall = calls.filter((c) => c.method === 'POST' && c.url === '/api/tracker/config').at(-1);
  assert.equal(saveCall.body.auth.user, 'new@example.com');
  assert.equal(saveCall.body.auth.token, 'new-jira-token-88bb');

  // Toggle to Server/DC without token -> Save disabled again, Test blocked.
  act(sec(), 'tracker-jira-deploy-server').click();
  await settle();
  assert.equal(act(sec(), 'tracker-save').disabled, true, 'switching deployment without token must disable Save');
  act(sec(), 'tracker-test').click();
  await settle();
  assert.equal(calls.filter((c) => c.url === '/api/tracker/test').length, 0, 'Server/DC toggle must not test stale Cloud profile');
});

// Bug caught (F2, E1): st.testError stayed visible or reappeared after re-entering a token, passing a test once OK_MS cleared feedback, discarding edits, or switching providers/auth method (including Use detected settings and Auto-detect from git remote).
test('Rules -> Issue tracker clears stale Jira testError on token input, passing test after OK_MS, discard, auth method, and provider switch', async () => {
  const detected = {
    provider: 'github',
    host: 'github.com',
    slug: 'acme/sample',
    remoteUrl: 'https://github.com/acme/sample.git',
    tracker: { type: 'github', host: 'github.com', repo: 'acme/sample' },
  };
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig({
      configured: true,
      tracker: { type: 'jira', host: 'https://example.atlassian.net', project: 'CHK', forge: 'auto', authRef: 'jira-main' },
      authRefs: [{ ref: 'jira-main', type: 'jira', method: 'token', host: 'https://example.atlassian.net', user: 'old@example.com', token: '****99aa' }],
      detected,
    })),
    'POST /api/tracker/detect': () => jsonRes(200, detected),
    'POST /api/tracker/test': () => jsonRes(200, {
      ok: true,
      type: 'jira',
      checks: [{ name: 'auth', ok: true, detail: 'ok' }],
    }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  const errBox = () => sec().querySelector('.tracker-test-box .tracker-banner-bad');

  const triggerTestError = async () => {
    const email = act(sec(), 'tracker-jira-email');
    email.value = 'new@example.com';
    email.dispatchEvent(new w.Event('input'));
    act(sec(), 'tracker-test').click();
    await settle();
    assert.match(errBox()?.textContent || '', /Re-enter your token/i);
  };

  // 1. Typing a token clears the banner immediately in syncLive.
  await triggerTestError();
  const tok = act(sec(), 'tracker-token-input');
  tok.value = 'fresh-token-1234';
  tok.dispatchEvent(new w.Event('input'));
  assert.equal(errBox(), null, 'typing a token must clear st.testError banner immediately');

  // 2. Running a passing test clears st.testError so it does not reappear after ACT_FEEDBACK OK_MS expires.
  tok.value = '';
  tok.dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-test').click();
  await settle();
  assert.match(errBox()?.textContent || '', /Re-enter your token/i);
  const email = act(sec(), 'tracker-jira-email');
  email.value = 'old@example.com';
  email.dispatchEvent(new w.Event('input'));
  act(sec(), 'tracker-test').click();
  await settle(); await settle();
  advance(w, 2600);
  await settle();
  assert.equal(errBox(), null, 'stale testError must not reappear above passing results after OK_MS');
  assert.ok(sec().querySelector('.tracker-test-list'), 'passing test results must remain visible');

  // 3. Discard clears st.testError.
  await triggerTestError();
  act(sec(), 'tracker-discard').click();
  await settle();
  assert.equal(errBox(), null, 'Discard must clear st.testError banner');

  // 4. Switching provider cards clears st.testError.
  await triggerTestError();
  act(sec(), 'tracker-pick-gitlab').click();
  await settle();
  assert.equal(errBox(), null, 'switching provider must clear st.testError banner');
  act(sec(), 'tracker-pick-jira').click();
  await settle();
  assert.equal(errBox(), null, 'returning to Jira must not restore stale testError');

  // 5. Switching auth method clears st.testError.
  await triggerTestError();
  act(sec(), 'tracker-auth-env').click();
  await settle();
  assert.equal(errBox(), null, 'switching auth method must clear st.testError banner');

  // 6. Switching via "Use detected settings" clears st.testError (E1).
  act(sec(), 'tracker-discard').click();
  await settle();
  await triggerTestError();
  act(sec(), 'tracker-apply-detect').click();
  await settle();
  assert.equal(errBox(), null, 'Use detected settings must clear st.testError banner');

  // 7. Switching via "Auto-detect from git remote" clears st.testError (E1).
  act(sec(), 'tracker-discard').click();
  await settle();
  await triggerTestError();
  act(sec(), 'tracker-detect').click();
  await settle(); await settle();
  assert.equal(errBox(), null, 'Auto-detect from git remote must clear st.testError banner');
});

// Bug caught (E6): renderJiraTestBanner dropped failed visibility/labels check details when auth and access passed.
test('Rules -> Issue tracker summary banner includes failed visibility and labels checks', async () => {
  const w = v2({ query: '?tab=rules&view=rules&group=tracker&repo=sample' });
  mockTrackerFetch(w, {
    'GET /api/tracker/config': () => jsonRes(200, baseConfig()),
    'POST /api/tracker/test': () => jsonRes(200, {
      ok: false,
      type: 'jira',
      checks: [
        { name: 'auth', ok: true, detail: 'ok' },
        { name: 'access', ok: true, detail: 'project CHK; 14 open issues match' },
        { name: 'labels', ok: false, detail: 'label probe rejected' },
        { name: 'visibility', ok: false, detail: 'anonymous HTTP 500' },
      ],
    }),
  });
  deliver(w, full());
  await settle(); await settle();
  const sec = () => rulesP(w).querySelector('[data-set="tracker"]');
  act(sec(), 'tracker-pick-jira').click();
  await settle();
  act(sec(), 'tracker-test').click();
  await settle(); await settle();
  const banner = act(sec(), 'tracker-jira-summary');
  assert.match(banner.className, /tracker-banner-bad/);
  assert.match(banner.textContent, /Visibility failed: anonymous HTTP 500/);
  assert.match(banner.textContent, /Labels failed: label probe rejected/);
});

// Bug caught (E5): Health tNames omitted jira and rendered lowercase "Issue tracker (jira)".
test('System -> Health displays capitalized Jira provider name', async () => {
  const d = full();
  d.panels.health.data.records = [{
    ...d.panels.health.data.records[0],
    repo: 'sample',
    trackerType: 'jira',
    trackerHealth: { type: 'jira', ok: true, reached: true, readAt: '1' },
    gh: true,
    ghReached: true,
  }];
  const w = v2({ tab: 'overview', open: ['health'] });
  deliver(w, d);
  w.history.replaceState(null, '', '?tab=overview&view=health');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  const text = panel(w, 'health').textContent;
  assert.match(text, /Issue tracker \(Jira\)/);
  assert.doesNotMatch(text, /Issue tracker \(jira\)/);
});

// Bug caught (E2): Add Project wizard skipped Jira live hints, coord/JQL/email validation, and draft reload of jiraDeploy/authUser.
test('Add Project wizard updates Jira hints live, validates coords/JQL/email, and restores jiraDeploy/authUser on reload', async () => {
  const draft = {
    step: 2,
    maxStep: 2,
    flow: 'add',
    target: '/srv/repos/sample',
    mode: 'folder',
    inspectResult: { name: 'sample', commit: 'a'.repeat(40), questions: [], remoteUrl: 'https://github.com/example/sample.git' },
    inspectedTarget: '/srv/repos/sample',
    projectName: 'sample',
    qAnswers: {},
    tracker: {
      draft: { type: 'jira', host: '', project: '', queueFilter: '', forge: 'auto', stateMap: { done: 'Done', canceled: 'Canceled' } },
      authMethod: 'env',
      authRef: 'jira-sample',
      envVar: 'JIRA_API_TOKEN',
      jiraDeploy: 'cloud',
      authUser: '',
    },
    needsToken: false,
  };
  const w = v2({ query: '?tab=rules&view=add-project' });
  w.sessionStorage.setItem('conveyor-project-wizard-draft', JSON.stringify(draft));
  mockTrackerFetch(w, {});
  const origFetch = w.fetch;
  w.fetch = (url, opts) => {
    if (String(url).startsWith('/api/projects/logins')) return jsonRes(200, { logins: [] });
    return origFetch(url, opts);
  };
  deliver(w, full());
  await settle(); await settle();
  const root = () => w.document.getElementById('project-wizard');

  // Empty host/project fails Next.
  act(root(), 'pw-next').click();
  await settle();
  assert.match(root().textContent, /Enter the Jira site URL and project key/);

  // Live JQL scope, JQL error, and atlassian.net warning update on input inside wizard.
  act(root(), 'tracker-host').value = 'https://example.atlassian.net';
  act(root(), 'tracker-host').dispatchEvent(new w.Event('input'));
  act(root(), 'tracker-project').value = 'CHK';
  act(root(), 'tracker-project').dispatchEvent(new w.Event('input'));
  act(root(), 'tracker-queue-filter').value = 'labels = "x" ORDER BY created DESC';
  act(root(), 'tracker-queue-filter').dispatchEvent(new w.Event('input'));
  assert.match(root().querySelector('.tracker-jql-scope').textContent, /project = "CHK"/);
  assert.equal(act(root(), 'tracker-jql-error').hidden, false);
  act(root(), 'pw-next').click();
  await settle();
  assert.match(root().textContent, /ORDER BY/);

  // Fix JQL, leave Cloud email blank -> Next asks for email.
  act(root(), 'tracker-queue-filter').value = 'labels = "x"';
  act(root(), 'tracker-queue-filter').dispatchEvent(new w.Event('input'));
  assert.equal(act(root(), 'tracker-jql-error').hidden, true);
  act(root(), 'pw-next').click();
  await settle();
  assert.match(root().textContent, /Enter your Jira Cloud email address/);

  // Fill email and confirm draft persists jiraDeploy/authUser; toggle to server and confirm host warning updates.
  act(root(), 'tracker-jira-email').value = 'dev@example.com';
  act(root(), 'tracker-jira-email').dispatchEvent(new w.Event('input'));
  const savedCloud = JSON.parse(w.sessionStorage.getItem('conveyor-project-wizard-draft'));
  assert.equal(savedCloud.tracker.jiraDeploy, 'cloud');
  assert.equal(savedCloud.tracker.authUser, 'dev@example.com');
  act(root(), 'tracker-jira-deploy-server').click();
  await settle();
  assert.equal(act(root(), 'tracker-jira-host-warn').hidden, false);
  const savedServer = JSON.parse(w.sessionStorage.getItem('conveyor-project-wizard-draft'));
  assert.equal(savedServer.tracker.jiraDeploy, 'server');
  assert.equal(root().querySelector('[data-act="tracker-jira-email"]'), null);

  // Reloading from saved draft restores jiraDeploy='server' (Email hidden).
  const w2 = v2({ query: '?tab=rules&view=add-project' });
  w2.sessionStorage.setItem('conveyor-project-wizard-draft', JSON.stringify(savedServer));
  const origFetch2 = w2.fetch;
  w2.fetch = (url, opts) => (String(url).startsWith('/api/projects/logins') ? jsonRes(200, { logins: [] }) : origFetch2(url, opts));
  deliver(w2, full());
  await settle(); await settle();
  assert.equal(w2.document.getElementById('project-wizard').querySelector('[data-act="tracker-jira-email"]'), null);
});

// A snapshot of one project, sample, on the tracker trackerType (undefined: its record names none).
const makeSnap = (trackerType) => {
  const d = full();
  const rec = { ...d.panels.health.data.records[0], repo: 'sample', gh: true, ghReached: true,
    cycles: [[1, 2]], queueError: 'rate limit', untimed: 1, timesPlan: { kind: 'card', file: 'scripts/test.sh' } };
  if (trackerType !== undefined) {
    rec.trackerType = trackerType;
    rec.trackerHealth = { type: trackerType, ok: true, reached: true, readAt: '1' };
  }
  d.panels.health.data.records = [rec];
  d.panels.board.data.cards = [
    { card: 'c-pin', kind: 'followup', title: 'Pinned', held: false, cardKind: 'followup', waitsFor: [], pins: ['c-pin'] },
    { card: 'c-held', kind: 'followup', title: 'Held', held: true, cardKind: 'followup', waitsFor: [] },
  ];
  d.panels.board.data.control = { ...d.panels.board.data.control, order: ['c-pin'] };
  d.panels.belt.data.cards = [{ ...d.panels.belt.data.cards[0], repo: 'sample', lane: 1, cardKind: 'issue' }];
  d.panels.landed.data.cards = [{ ...d.panels.landed.data.cards[0], repo: 'sample', issue: 0, url: null,
    step: 'landed', sha: 'abc', body: 'Work', card: 'c-landed', name: 'Main is red' }];
  d.panels.rules.data.cards = [{ card: 'c-r1', title: 'R1', kind: 'Tests page', cardKind: 'test', held: false, rule: null, waitsFor: [] }];
  d.panels.rules.data.control = { ...d.panels.rules.data.control, cap: 2, lanes: [['issue'], ['test']],
    rules: { ...d.panels.rules.data.control.rules, testissues: false } };
  d.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], docs: { entries: [], batched: {} }, batched: {},
    security: { repoVisibility: 'public', open: [], filed: [], dismissed: [] } }];
  return d;
};

// A snapshot of two projects, proj-gh on GitHub and proj-jr on Jira, each with a card and a dependency not read.
const mixedSnap = () => {
  const d = full();
  const r0 = d.panels.health.data.records[0];
  d.panels.health.data.records = [
    { ...r0, repo: 'proj-gh', trackerType: 'github', trackerHealth: { type: 'github', ok: true, reached: true, readAt: '1' } },
    { ...r0, repo: 'proj-jr', trackerType: 'jira', trackerHealth: { type: 'jira', ok: true, reached: true, readAt: '1' } },
  ];
  d.panels.belt.data.cards = [
    { ...d.panels.belt.data.cards[0], repo: 'proj-gh', card: 'c-gh', lane: 1, cardKind: 'issue' },
    { ...d.panels.belt.data.cards[0], repo: 'proj-jr', card: 'c-jr', lane: 2, cardKind: 'issue' },
  ];
  d.panels.needs.data.cards = { ...(d.panels.needs.data.cards || {}), before: null, blocked: [], waiting: [], farDeps: [
    { repo: 'proj-gh', issue: 1, title: 'GH dep', ref: 'o/r#9', line: 'Depends on: o/r#9', reason: '404' },
    { repo: 'proj-jr', issue: 2, title: 'JR dep', ref: 'o/r#8', line: 'Depends on: o/r#8', reason: '403' },
  ] };
  return d;
};

// Bug: with the queue not read, the snapshot's own issuesError ("GitHub did not ...") hid the tracker-aware text.
test('An issue list that was not read names the tracker of the project in Queue and Rules', async () => {
  const d = makeSnap('jira');
  for (const id of ['board', 'rules']) Object.assign(d.panels[id].data, { queue: null, waits: null, issuesError: 'GitHub did not list the open issues on host-1.' });
  const w = v2({ list: ['board', 'rules'], query: '?tab=overview&view=board' });
  deliver(w, d);
  await settle();
  for (const id of ['board', 'rules-produce', 'rules-issues']) {
    const text = shown(w, id).textContent;
    assert.match(text, /Jira did not list the open issues on host-1\./, id);
    assert.doesNotMatch(text, /GitHub did not list/, id);
  }
});

// Bug: after a switch from GitHub to Jira, the Push step of a card whose issue GitHub left open blamed Jira, which never
// tried to close it. A close that another tracker refused names none: its record does not say which one tried.
test('A failed close names GitHub only where its recorded reason does, whatever tracker the project has now', async () => {
  const d = makeSnap('jira'), c0 = d.panels.belt.data.cards[0], label = 'GitHub did not close the issue';
  d.panels.belt.data.cards = ['GitHub still shows the issue open 90 s after the push of abc', 'tracker could not close issue #7 after the push of abc: 401']
    .map((why, i) => ({ ...c0, card: `c-close-${i}`, issue: 7 + i, lane: i + 1, landed: true, step: 'issue', track: trackOf('+++++!', label, { reason: `${label}: ${why}` }) }));
  const w = v2({ tab: 'overview', query: '?tab=overview&view=belt', open: ['belt'] });
  deliver(w, d);
  await settle();
  const said = Array.from(shown(w, 'belt').querySelectorAll('.track6 li[data-state="failed"]'), (el) => el.getAttribute('aria-label'));
  assert.equal(said.length, 2);
  assert.match(said[0], /: GitHub did not close the issue: GitHub still shows the issue open/);
  assert.match(said[1], /: The issue tracker did not close the issue: tracker could not close issue #7/);
  const text = shown(w, 'belt').textContent;
  assert.doesNotMatch(text, /Jira did not close/);
  // The rows' own words, from the label, which has no reason in it.
  assert.match(text, /GitHub did not close the issue(?!:)/);
  assert.match(text, /The issue tracker did not close the issue(?!:)/);
});

// Bug: filtered to the Jira project, the error said Jira failed, though the read that failed can be another project's.
test('Needs you filtered to one project names no tracker for an issue list that was not read', async () => {
  const d = mixedSnap(), m = d.panels.machine.data;
  m.repos = ['proj-gh', 'proj-jr'];
  m.projects = m.repos.map((repo) => ({ ...m.projects[0], repo }));
  const w = v2({ tab: 'overview', query: '?tab=overview&view=belt', open: ['belt', 'needs'] });
  deliver(w, d);
  await settle();
  showAt(w, 'proj-jr');
  await settle();
  const text = panel(w, 'needs').textContent;
  assert.doesNotMatch(text, /its state: 404/, 'the filter is on');
  assert.match(text, /The issue tracker did not list the open issues\./);
});

// Bug caught (#4724): Rules, Queue, Tests, Belt, Landed, Self-heals, and Health hardcoded "GitHub issue" for projects
// on non-GitHub trackers, defaulted missing trackerType to GitHub, or leaked one project's tracker onto another row.
test('Board texts follow each project trackerType for jira, local, missing, mixed, and github', async () => {
  // 1. Jira: Rules, Queue, Tests, Health, Belt, Self-heals show no "GitHub issue" and show Jira phrasing; Landed's
  // Save a record, which files on GitHub, says so.
  {
    const w = v2({ tab: 'rules', query: '?tab=rules&view=rules&group=automation' });
    deliver(w, makeSnap('jira'));
    await settle();
    const rt = rulesP(w).textContent;
    assert.doesNotMatch(rt, /GitHub issue/i);
    assert.match(rt, /Jira issue/);
  }
  {
    const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
    deliver(w, makeSnap('jira'));
    await settle();
    const bt = shown(w, 'board').textContent;
    assert.doesNotMatch(bt, /GitHub issue/i);
    assert.match(bt, /Jira issue/);
  }
  {
    const w = v2({ tab: 'overview', open: ['health'] });
    deliver(w, makeSnap('jira'));
    w.history.replaceState(null, '', '?tab=overview&view=health');
    w.dispatchEvent(new w.PopStateEvent('popstate'));
    await settle();
    const ht = panel(w, 'health').textContent;
    const ttip = panel(w, 'health').querySelector('[data-check="Test times"]').dataset.tip;
    assert.doesNotMatch(ht, /GitHub issue/i);
    assert.doesNotMatch(ttip, /GitHub issue/i);
    assert.match(ttip, /no Jira issue/);
    assert.match(ht, /on Jira\./);
    assert.match(ht, /Issue tracker \(Jira\)/);
  }
  {
    const w = v2({ query: '?tab=overview&view=landed', open: ['landed'] });
    deliver(w, makeSnap('jira'));
    await settle();
    // Bug: the button named Jira, but `cardissue` files the record with gh.
    assert.equal(shown(w, 'landed').querySelector('[data-act="card-issue"]').textContent, 'Save a record on GitHub');
  }
  {
    const w = v2({ tab: 'overview', query: '?tab=overview&view=belt', open: ['belt'] });
    deliver(w, makeSnap('jira'));
    await settle();
    assert.equal(shown(w, 'belt').querySelector('.lane-chip').title, 'Jira issues');
  }
  {
    const w = v2({ query: '?tab=selfheals&view=security&project=sample' });
    deliver(w, makeSnap('jira'));
    await settle();
    assert.match(w.document.querySelector('.sh-pane-security .chip.chip-purple').textContent, /no public Jira issue/);
  }
  {
    // Bug (#4725): the Plan page's controls stayed "GitHub issue" when the project uses Jira.
    const w = v2({ tab: 'plan', query: '?tab=plan' });
    deliver(w, makeSnap('jira'));
    await settle();
    assert.match(w.document.body.textContent, /Load Jira issue/);
  }
  // 2. Local Markdown: "local issue" and "locally".
  {
    const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
    deliver(w, makeSnap('local'));
    await settle();
    const bt = shown(w, 'board').textContent;
    assert.doesNotMatch(bt, /GitHub issue/i);
    assert.match(bt, /local issue/);
  }
  // 3. Missing trackerType: "issue" with no name, never "GitHub".
  {
    const w = v2({ tab: 'overview', open: ['health'] });
    deliver(w, makeSnap(undefined));
    w.history.replaceState(null, '', '?tab=overview&view=health');
    w.dispatchEvent(new w.PopStateEvent('popstate'));
    await settle();
    const ht = panel(w, 'health').textContent;
    const ttip = panel(w, 'health').querySelector('[data-check="Test times"]').dataset.tip;
    assert.doesNotMatch(ht, /GitHub/i);
    assert.doesNotMatch(ttip, /GitHub/i);
    assert.match(ttip, /with no issue,/);
    assert.doesNotMatch(ht, /Issue tracker \(GitHub\)/);
    assert.match(ht, /Issue tracker/);
  }
  // 4. Two projects on different trackers: each row names its own tracker, multi-project error names none.
  {
    const w = v2({ tab: 'overview', query: '?tab=overview&view=belt', open: ['belt', 'needs'] });
    deliver(w, mixedSnap());
    await settle();
    const laneTitles = Array.from(shown(w, 'belt').querySelectorAll('.lane-chip'), (el) => el.title);
    assert.deepEqual(laneTitles, ['GitHub issues', 'Jira issues']);
    const nt = panel(w, 'needs').textContent;
    assert.match(nt, /The issue tracker did not list the open issues\./);
    assert.match(nt, /GitHub did not give its state: 404/);
    // Bug: the row named Jira, the waiting issue's tracker, but the engine reads the other repository's issue with gh.
    assert.match(nt, /GitHub did not give its state: 403/);
  }
  // 5. GitHub keeps its texts unchanged.
  {
    const w = v2({ query: '?tab=overview&view=landed', open: ['landed'] });
    deliver(w, makeSnap('github'));
    await settle();
    assert.equal(shown(w, 'landed').querySelector('[data-act="card-issue"]').textContent, 'Save a record on GitHub');
  }
});

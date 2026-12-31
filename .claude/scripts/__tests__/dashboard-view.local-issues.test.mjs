// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for the inline Local Markdown Issue Composer & Viewer Drawer (parts/local-issues.js),
// Board + New issue button (parts/board-filters.js), and clickable local #N links (parts/app-text.js).
import assert from 'node:assert/strict';
import { cases, full, deliver, settle, act, bcard } from './dashboard-view.helpers.mjs';
import { coreOf, v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

function jsonRes(status, data) {
  return Promise.resolve({
    ok: status >= 200 && status < 300,
    status,
    text: () => Promise.resolve(JSON.stringify(data)),
    json: () => Promise.resolve(data),
  });
}

function localData() {
  const d = full();
  d.panels.health.data.records = [{
    ...d.panels.health.data.records[0],
    repo: 'sample',
    trackerType: 'local',
    trackerHealth: { type: 'local', ok: true, reached: true, why: null, readAt: '1' },
  }];
  return d;
}

function mockLocalFetch(w, handlers) {
  const calls = [];
  const orig = w.fetch;
  w.fetch = (url, opts = {}) => {
    const u = String(url);
    if (u.startsWith('/api/tracker/local/')) {
      const method = (opts.method || 'GET').toUpperCase();
      const body = opts.body ? JSON.parse(opts.body) : null;
      const path = u.split('?')[0];
      calls.push({ method, url: u, path, body });
      const key = `${method} ${path}`;
      if (handlers[key]) return handlers[key](u, body, opts);
      return jsonRes(404, { error: `unmocked ${key}` });
    }
    return orig ? orig(url, opts) : jsonRes(404, {});
  };
  return calls;
}

const VALID_BODY = '## Context\nDetails.\n\n## Done when\n- Verify offline.\n';

// Bug caught: non-local projects showing + New issue or replacing external issue links with the local drawer button.
test('non-local project hides + New issue and keeps external issue links', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  deliver(w, full());
  assert.equal(w.document.querySelector('[data-act="local-issue-new"]'), null);
  assert.equal(w.document.querySelector('[data-act="local-issue-open"]'), null);
  assert.ok(bcard(w, 20).querySelector('a.issue'));
});

// Bug caught: held card reference with url: null before health loads turning S.d.repo into a broken sample/issues/7 link (E5).
test('waiting card ref with url null before health loads renders plain text, not repo/issues/N', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d = full();
  d.panels.health.data.records = [];
  d.panels.board.data.held = [{ repo: 'sample', card: null, issue: 76, title: 'Umbrella', url: null, umbrella: [7] }];
  deliver(w, d);
  const card = bcard(w, 76);
  assert.ok(card, 'expected held umbrella card #76');
  card.click();
  const insp = w.document.querySelector('.board-inspector');
  assert.ok(insp, 'expected Issue Inspector for held umbrella card #76');
  assert.equal(card.querySelector('a[href="sample/issues/7"]'), null, 'must not build broken relative sample/issues/7 link');
  assert.equal(insp.querySelector('a[href="sample/issues/7"]'), null, 'must not build broken relative sample/issues/7 link in inspector');
  const sliceSpan = insp.querySelector('.board-slice span.issue');
  assert.ok(sliceSpan && sliceSpan.textContent === '#7', 'expected plain #7 span before health loads');
});

// Bug caught: umbrella slice #7 on a known Local Markdown project failing to open the inline drawer via refOf.
test('waiting card ref on known local project renders inline drawer button', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const dl = localData();
  dl.panels.board.data.held = [{ repo: 'sample', card: null, issue: 76, title: 'Umbrella', url: null, umbrella: [7] }];
  deliver(w, dl);
  bcard(w, 76).click();
  const sliceBtn = w.document.querySelector('.board-inspector .board-slice button.local-issue-link');
  assert.ok(sliceBtn && sliceBtn.textContent === '#7', 'expected inline drawer button once local trackerType is known');
});

// Bug caught: Local Markdown project missing + New issue, allowing submit before server issueform() check passes, or posting wrong destination.
test('local project opens composer, validates via server check, and creates issues in Held and Queue', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  let createdNum = 10;
  const calls = mockLocalFetch(w, {
    'POST /api/tracker/local/issues/check': (_u, body) => (
      body.body && body.body.includes('## Done when')
        ? jsonRes(200, { ok: true, error: '', items: 1 })
        : jsonRes(200, { ok: false, error: 'Add one "## Done when" section.', items: 0 })
    ),
    'POST /api/tracker/local/issues': (_u, body) => {
      createdNum += 1;
      return jsonRes(201, {
        ok: true,
        destination: body.destination,
        issue: {
          number: createdNum, title: body.title, body: body.body, state: 'OPEN',
          labels: body.labels.map((name) => ({ name })), comments: [], author: { login: 'owner' },
        },
      });
    },
    'GET /api/tracker/local/issues/11': () => jsonRes(200, {
      ok: true,
      issue: {
        number: 11, title: 'Offline task', body: VALID_BODY, state: 'OPEN',
        labels: [{ name: 'bug' }, { name: 'P1' }], comments: [], author: { login: 'owner' },
      },
    }),
  });
  deliver(w, localData());

  const newBtn = w.document.querySelector('[data-act="local-issue-new"]');
  assert.ok(newBtn, 'expected + New issue button on local project');
  newBtn.click();
  await settle();
  const drawer = w.document.querySelector('.local-issue-drawer');
  assert.ok(drawer && !drawer.hidden, 'composer drawer should open');

  const titleIn = act(drawer, 'local-title');
  const bodyIn = act(drawer, 'local-body');
  const heldBtn = act(drawer, 'local-create-held');
  const queueBtn = act(drawer, 'local-create-queue');
  assert.equal(heldBtn.disabled, true, 'empty title must disable create');
  assert.equal(queueBtn.disabled, true);

  titleIn.value = 'Offline task';
  titleIn.dispatchEvent(new w.Event('input'));
  bodyIn.value = 'missing done when';
  bodyIn.dispatchEvent(new w.Event('input'));
  await settle();
  assert.equal(heldBtn.disabled, true, 'invalid Done when must disable create');
  assert.match(drawer.querySelector('.local-issue-check').textContent, /Done when/);

  bodyIn.value = VALID_BODY;
  bodyIn.dispatchEvent(new w.Event('input'));
  await settle();
  act(drawer, 'local-labels').value = 'bug, P1, bug';
  assert.equal(heldBtn.disabled, false);
  assert.equal(queueBtn.disabled, false);

  queueBtn.click();
  await settle(); await settle();
  const post = calls.find((c) => c.method === 'POST' && c.path === '/api/tracker/local/issues');
  assert.ok(post, 'expected POST /api/tracker/local/issues');
  assert.equal(post.body.destination, 'queue');
  assert.deepEqual(post.body.labels, ['bug', 'P1']);
  assert.equal(w.document.querySelector('.local-issue-drawer').dataset.mode, 'viewer');
});

test('Open local issue and comment times must follow preferences across midnight without losing a draft', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const issue = {
    number: 20, title: 'Local bug', state: 'CLOSED', createdAt: '2026-12-20T00:00:00Z',
    closedAt: '2026-12-20T02:00:00Z', comments: [{ body: 'Done', createdAt: '2026-12-20T01:00:00.123Z' }],
  };
  mockLocalFetch(w, { 'GET /api/tracker/local/issues/20': () => jsonRes(200, { issue }) });
  deliver(w, localData());
  bcard(w, 20).querySelector('button.local-issue-link').click();
  await settle();
  const drawer = w.document.querySelector('.local-issue-drawer');
  assert.match(drawer.textContent, /created 12\/19\/2026, 7:00 PM/);
  const draft = act(drawer, 'local-comment-body'), app = coreOf(w);
  draft.value = 'Unsent';
  draft.focus();
  app.change(() => {
    app.prefs.timezone = 'Asia/Tokyo';
    app.prefs.date = 'dd/mm/yyyy';
    app.prefs.time = '24-hour';
  });
  assert.match(drawer.textContent, /created 20\/12\/2026, 09:00/);
  assert.match(drawer.textContent, /closed 20\/12\/2026, 11:00/);
  assert.match(drawer.querySelector('.local-issue-comment-head').textContent, /20\/12\/2026, 10:00/);
  assert.equal(w.document.activeElement, draft);
  assert.equal(draft.value, 'Unsent');
});

// Bug caught: clicking #N on a local project failing to open the drawer or failing edit/comment/close/reopen calls.
test('clicking #N on local project opens drawer to edit, comment, close, and reopen', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const issueState = {
    number: 20, title: 'Local bug', body: VALID_BODY, state: 'OPEN',
    stateReason: null, labels: [{ name: 'bug' }], milestone: null,
    author: { login: 'owner' }, comments: [],
  };
  const calls = mockLocalFetch(w, {
    'GET /api/tracker/local/issues/20': () => jsonRes(200, { ok: true, issue: structuredClone(issueState) }),
    'PATCH /api/tracker/local/issues/20': (_u, body) => {
      if (body.title) issueState.title = body.title;
      if (body.body !== undefined) issueState.body = body.body;
      if (body.labels) issueState.labels = body.labels.map((name) => ({ name }));
      if (body.state === 'closed') { issueState.state = 'CLOSED'; issueState.stateReason = 'COMPLETED'; }
      if (body.state === 'open') { issueState.state = 'OPEN'; issueState.stateReason = 'REOPENED'; }
      return jsonRes(200, { ok: true, issue: structuredClone(issueState) });
    },
    'POST /api/tracker/local/issues/20/comments': (_u, body) => {
      issueState.comments.push({ author: { login: 'owner' }, body: body.body, createdAt: '2026-12-21T12:00:00Z' });
      return jsonRes(201, { ok: true, issue: structuredClone(issueState) });
    },
  });
  deliver(w, localData());

  const linkBtn = bcard(w, 20).querySelector('button.local-issue-link');
  assert.ok(linkBtn, 'local issue #20 should render as inline drawer button');
  linkBtn.click();
  await settle(); await settle();

  const drawer = () => w.document.querySelector('.local-issue-drawer');
  assert.match(drawer().querySelector('header h2').textContent, /#20 Local bug/);

  act(drawer(), 'local-edit').click();
  act(drawer(), 'local-edit-title').value = 'Local bug fixed';
  act(drawer(), 'local-edit-labels').value = 'bug, P0';
  act(drawer(), 'local-save').click();
  await settle(); await settle();
  assert.match(drawer().querySelector('header h2').textContent, /Local bug fixed/);

  act(drawer(), 'local-comment-body').value = 'Looks good';
  act(drawer(), 'local-comment-submit').click();
  await settle(); await settle();
  assert.match(drawer().textContent, /Looks good/);

  act(drawer(), 'local-close').click();
  await settle(); await settle();
  assert.ok(act(drawer(), 'local-reopen'), 'closed issue should offer Reopen');

  act(drawer(), 'local-reopen').click();
  await settle(); await settle();
  assert.ok(act(drawer(), 'local-close'), 'reopened issue should offer Close');
  assert.equal(calls.filter((c) => c.method === 'PATCH').length, 3);
});

// Bug caught: delayed close showed no Closing state or dropped Closed result when local-close swapped to local-reopen.
test('delayed close shows Closing then Closed in shared toast when control disappears, and failed actions keep text', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const issueState = {
    number: 20, title: 'Local bug', body: VALID_BODY, state: 'OPEN',
    stateReason: null, labels: [{ name: 'bug' }], milestone: null,
    author: { login: 'owner' }, comments: [],
  };
  let resolveClose, failNextPatch = false, failComment = true;
  mockLocalFetch(w, {
    'GET /api/tracker/local/issues/20': () => jsonRes(200, { ok: true, issue: structuredClone(issueState) }),
    'PATCH /api/tracker/local/issues/20': (_u, body) => {
      if (failNextPatch) return jsonRes(500, { error: 'Disk full.' });
      if (body.state === 'closed') {
        return new Promise((res) => {
          resolveClose = () => {
            issueState.state = 'CLOSED';
            issueState.stateReason = 'COMPLETED';
            res(jsonRes(200, { ok: true, issue: structuredClone(issueState) }));
          };
        });
      }
      if (body.state === 'open') {
        issueState.state = 'OPEN';
        issueState.stateReason = 'REOPENED';
      }
      return jsonRes(200, { ok: true, issue: structuredClone(issueState) });
    },
    'POST /api/tracker/local/issues/20/comments': (_u, body) => {
      if (failComment) return jsonRes(500, { error: 'Comment refused.' });
      issueState.comments.push({ author: { login: 'owner' }, body: body.body, createdAt: '2026-12-21T12:00:00Z' });
      return jsonRes(201, { ok: true, issue: structuredClone(issueState) });
    },
  });
  deliver(w, localData());
  bcard(w, 20).querySelector('button.local-issue-link').click();
  await settle(); await settle();
  const drawer = () => w.document.querySelector('.local-issue-drawer');
  const toasts = () => Array.from(w.document.querySelectorAll('#toast-stack .toast'));

  // Delayed close shows Closing in the button, then Closed in the shared toast after the button swaps to Reopen.
  const closeBtn = act(drawer(), 'local-close');
  closeBtn.click();
  assert.equal(closeBtn.classList.contains('is-run'), true);
  assert.equal(closeBtn.textContent, 'Closing');
  resolveClose();
  await settle(); await settle();
  assert.ok(act(drawer(), 'local-reopen'));
  assert.ok(toasts().some((t) => /Closed/.test(t.textContent) && /Issue closed\./.test(t.textContent)), 'expected Closed toast after button swapped');

  // Reopen succeeds and posts Reopened toast when button swaps back to Close without keeping ✓ Closed.
  act(drawer(), 'local-reopen').click();
  await settle(); await settle();
  const reopenCloseBtn = act(drawer(), 'local-close');
  assert.ok(reopenCloseBtn);
  assert.equal(reopenCloseBtn.disabled, false);
  assert.equal(reopenCloseBtn.textContent, 'Close issue');
  assert.ok(toasts().some((t) => /Reopened/.test(t.textContent)));

  // Failed comment keeps typed text, shows Try again and reason beside button; retry succeeds with ✓ Posted.
  const ta = act(drawer(), 'local-comment-body');
  ta.value = 'Keep this comment';
  act(drawer(), 'local-comment-submit').click();
  await settle(); await settle();
  assert.equal(ta.value, 'Keep this comment');
  assert.equal(act(drawer(), 'local-comment-submit').textContent, 'Try again');
  assert.match(act(drawer(), 'local-comment-submit').parentElement.querySelector('.af-why').textContent, /Comment refused\./);

  failComment = false;
  act(drawer(), 'local-comment-submit').click();
  assert.equal(act(drawer(), 'local-comment-submit').textContent, 'Posting');
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-comment-submit').classList.contains('is-ok'), true);
  assert.match(act(drawer(), 'local-comment-submit').textContent, /Posted/);
  assert.equal(act(drawer(), 'local-comment-body').value, '');

  // Failed edit keeps editor open with entered values and shows Try again + reason.
  failNextPatch = true;
  act(drawer(), 'local-edit').click();
  act(drawer(), 'local-edit-title').value = 'Edited unsaved title';
  act(drawer(), 'local-save').click();
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-edit-title').value, 'Edited unsaved title');
  assert.equal(act(drawer(), 'local-save').textContent, 'Try again');
  assert.match(act(drawer(), 'local-save').parentElement.querySelector('.af-why').textContent, /Disk full\./);
});

// Bug caught: composer create lost factual destination message or cleared inputs on failure.
test('local issue composer shows Creating, keeps inputs on failure, and shows Created toast on success', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  let failCreate = true;
  mockLocalFetch(w, {
    'POST /api/tracker/local/issues/check': () => jsonRes(200, { ok: true, error: '', items: 1 }),
    'POST /api/tracker/local/issues': (_u, body) => (failCreate
      ? jsonRes(500, { error: 'Cannot write issue.' })
      : jsonRes(201, { ok: true, issue: { number: 12, title: body.title, body: body.body, state: 'OPEN', labels: [], comments: [] } })),
    'GET /api/tracker/local/issues/12': () => jsonRes(200, { ok: true, issue: { number: 12, title: 'Retry task', body: VALID_BODY, state: 'OPEN', labels: [], comments: [] } }),
  });
  deliver(w, localData());
  w.document.querySelector('[data-act="local-issue-new"]').click();
  await settle();
  const drawer = () => w.document.querySelector('.local-issue-drawer');
  act(drawer(), 'local-title').value = 'Retry task';
  act(drawer(), 'local-title').dispatchEvent(new w.Event('input'));
  act(drawer(), 'local-body').value = VALID_BODY;
  act(drawer(), 'local-body').dispatchEvent(new w.Event('input'));
  await settle();

  act(drawer(), 'local-create-queue').click();
  assert.equal(act(drawer(), 'local-create-queue').textContent, 'Creating');
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-title').value, 'Retry task');
  assert.equal(act(drawer(), 'local-create-queue').textContent, 'Try again');
  assert.match(act(drawer(), 'local-create-queue').parentElement.querySelector('.af-why').textContent, /Cannot write issue\./);

  failCreate = false;
  act(drawer(), 'local-create-queue').click();
  await settle(); await settle();
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast'));
  assert.ok(toasts.some((t) => /Created/.test(t.textContent) && /Created #12 in Queue\./.test(t.textContent)));
  assert.equal(drawer().dataset.mode, 'viewer');
});

// Bug caught: E7 — failing Create & Queue then succeeding with Create in Held left a persistent Creating failed toast.
test('local issue composer clears the other destination failure when create succeeds', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  mockLocalFetch(w, {
    'POST /api/tracker/local/issues/check': () => jsonRes(200, { ok: true, error: '', items: 1 }),
    'POST /api/tracker/local/issues': (_u, body) => (body.destination === 'queue'
      ? jsonRes(500, { error: 'Queue refused.' })
      : jsonRes(201, { ok: true, issue: { number: 15, title: body.title, body: body.body, state: 'OPEN', labels: [], comments: [] } })),
    'GET /api/tracker/local/issues/15': () => jsonRes(200, { ok: true, issue: { number: 15, title: 'Held task', body: VALID_BODY, state: 'OPEN', labels: [], comments: [] } }),
  });
  deliver(w, localData());
  w.document.querySelector('[data-act="local-issue-new"]').click();
  await settle();
  const drawer = () => w.document.querySelector('.local-issue-drawer');
  act(drawer(), 'local-title').value = 'Held task';
  act(drawer(), 'local-title').dispatchEvent(new w.Event('input'));
  act(drawer(), 'local-body').value = VALID_BODY;
  act(drawer(), 'local-body').dispatchEvent(new w.Event('input'));
  await settle();

  act(drawer(), 'local-create-queue').click();
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-create-queue').textContent, 'Try again');

  act(drawer(), 'local-create-held').click();
  await settle(); await settle();
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast'));
  assert.ok(toasts.some((t) => /Created/.test(t.textContent) && /Created #15 in Held\./.test(t.textContent)));
  assert.equal(toasts.some((t) => /Creating failed|Queue refused/.test(t.textContent)), false);
});

// Bug caught: F1 — closing a local-issue drawer after a failed action spawned a persistent error toast with a dead Show button, and reopening composer kept stale failed create keys.
test('closing local issue composer or viewer after failure clears failed feedback and reopening composer clears stale create failures', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const issueState = {
    number: 20, title: 'Local bug', body: VALID_BODY, state: 'OPEN',
    stateReason: null, labels: [{ name: 'bug' }], milestone: null,
    author: { login: 'owner' }, comments: [],
  };
  mockLocalFetch(w, {
    'POST /api/tracker/local/issues/check': () => jsonRes(200, { ok: true, error: '', items: 1 }),
    'POST /api/tracker/local/issues': () => jsonRes(500, { error: 'Queue refused.' }),
    'GET /api/tracker/local/issues/20': () => jsonRes(200, { ok: true, issue: structuredClone(issueState) }),
    'PATCH /api/tracker/local/issues/20': () => jsonRes(500, { error: 'Save refused.' }),
  });
  deliver(w, localData());
  const drawer = () => w.document.querySelector('.local-issue-drawer');
  const errToasts = () => Array.from(w.document.querySelectorAll('#toast-stack .toast.toast-bad, #toast-stack .toast'))
    .filter((t) => /failed|Queue refused|Save refused/.test(t.textContent));

  // Composer: fail Create & Queue, close via Close button -> no error toast and key cleared.
  w.document.querySelector('[data-act="local-issue-new"]').click();
  await settle();
  act(drawer(), 'local-title').value = 'Fail then close';
  act(drawer(), 'local-title').dispatchEvent(new w.Event('input'));
  act(drawer(), 'local-body').value = VALID_BODY;
  act(drawer(), 'local-body').dispatchEvent(new w.Event('input'));
  await settle();
  act(drawer(), 'local-create-queue').click();
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-create-queue').textContent, 'Try again');
  drawer().querySelector('[data-close-overlay]').click();
  await settle();
  assert.equal(errToasts().length, 0, 'closing composer after failure must not leave an error toast');
  assert.equal(w.ACT_FEEDBACK.isActive('local-issue:sample:create:queue'), false);

  // Composer: fail again, hide outside CT_OVERLAYS, then reopen -> stale create failure key cleared.
  w.document.querySelector('[data-act="local-issue-new"]').click();
  await settle();
  act(drawer(), 'local-title').value = 'Fail then reopen';
  act(drawer(), 'local-title').dispatchEvent(new w.Event('input'));
  act(drawer(), 'local-body').value = VALID_BODY;
  act(drawer(), 'local-body').dispatchEvent(new w.Event('input'));
  await settle();
  act(drawer(), 'local-create-queue').click();
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.isActive('local-issue:sample:create:queue'), true);
  drawer().hidden = true;
  w.document.querySelector('[data-act="local-issue-new"]').click();
  await settle();
  assert.equal(w.ACT_FEEDBACK.isActive('local-issue:sample:create:queue'), false, 'openComposer must clear prior create failure keys');
  drawer().querySelector('[data-close-overlay]').click();
  await settle();

  // Viewer: fail Save changes, close via Escape -> no error toast and key cleared.
  bcard(w, 20).querySelector('button.local-issue-link').click();
  await settle(); await settle();
  act(drawer(), 'local-edit').click();
  act(drawer(), 'local-save').click();
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-save').textContent, 'Try again');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  await settle();
  assert.equal(errToasts().length, 0, 'pressing Escape after Save changes failure must not leave an error toast');
  assert.equal(w.ACT_FEEDBACK.isActive('local-issue:sample:20:save'), false);
});

// Bug caught: F2 — Edit during delayed Close issue or Cancel during delayed Save changes hid .af-why and stranded buttons disabled.
test('local issue viewer disables sibling controls during in-flight PATCH so failures restore Try again and controls', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const issueState = {
    number: 20, title: 'Local bug', body: VALID_BODY, state: 'OPEN',
    stateReason: null, labels: [{ name: 'bug' }], milestone: null,
    author: { login: 'owner' }, comments: [],
  };
  let rejectPatch;
  mockLocalFetch(w, {
    'GET /api/tracker/local/issues/20': () => jsonRes(200, { ok: true, issue: structuredClone(issueState) }),
    'PATCH /api/tracker/local/issues/20': () => new Promise((res) => {
      rejectPatch = (error) => res(jsonRes(500, { error }));
    }),
  });
  deliver(w, localData());
  bcard(w, 20).querySelector('button.local-issue-link').click();
  await settle(); await settle();
  const drawer = () => w.document.querySelector('.local-issue-drawer');

  // Delayed Close issue disables Edit and Comment submit; clicking Edit does nothing; failure restores controls and shows reason.
  act(drawer(), 'local-close').click();
  assert.equal(act(drawer(), 'local-edit').disabled, true, 'Edit must be disabled during in-flight Close issue');
  assert.equal(act(drawer(), 'local-comment-submit').disabled, true, 'Post comment must be disabled during in-flight Close issue');
  act(drawer(), 'local-edit').click();
  assert.equal(act(drawer(), 'local-save'), null, 'Edit click during in-flight close must not switch to editor');
  rejectPatch('Close refused.');
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-close').disabled, false);
  assert.equal(act(drawer(), 'local-close').textContent, 'Try again');
  assert.match(act(drawer(), 'local-close').parentElement.querySelector('.af-why').textContent, /Close refused\./);
  assert.equal(act(drawer(), 'local-edit').disabled, false);
  assert.equal(act(drawer(), 'local-comment-submit').disabled, false);

  // Delayed Save changes disables Cancel and Close issue; clicking Cancel does nothing; failure restores controls and shows reason.
  act(drawer(), 'local-edit').click();
  act(drawer(), 'local-save').click();
  assert.equal(act(drawer(), 'local-cancel-edit').disabled, true, 'Cancel must be disabled during in-flight Save changes');
  assert.equal(act(drawer(), 'local-close').disabled, true, 'Close issue must be disabled during in-flight Save changes');
  act(drawer(), 'local-cancel-edit').click();
  assert.ok(act(drawer(), 'local-save'), 'Cancel click during in-flight save must not exit editor');
  rejectPatch('Save refused.');
  await settle(); await settle();
  assert.equal(act(drawer(), 'local-save').disabled, false);
  assert.equal(act(drawer(), 'local-save').textContent, 'Try again');
  assert.match(act(drawer(), 'local-save').parentElement.querySelector('.af-why').textContent, /Save refused\./);
  assert.equal(act(drawer(), 'local-cancel-edit').disabled, false);
  assert.equal(act(drawer(), 'local-close').disabled, false);
  assert.equal(act(drawer(), 'local-edit').disabled, true, 'Edit stays disabled while still in editor mode');
});

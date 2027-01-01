// SPDX-License-Identifier: Apache-2.0
// View and unit checks for /terminal @ files, / skills, Quick Commands, Session History, and Continue in… handoff (#4660).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { makeFakeVisualViewport, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, jsonResp } from './dashboard-view.terminal-helpers.mjs';

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

function textResp(body, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: () => null },
    text: async () => String(body),
    json: async () => JSON.parse(String(body)),
  };
}

const DASH_DIR = path.resolve(import.meta.dirname, '../../dashboard');

function baseSession(overrides = {}) {
  return {
    id: 'term-1',
    kind: 'lane-fast',
    repo: 'sample',
    cli: 'claude',
    label: 'sample (claude)',
    mode: 'auto',
    dead: false,
    agentState: 'idle',
    ...overrides,
  };
}

function capResp(sessions, extra = {}) {
  return jsonResp({
    mode: 'local',
    enrolled: true,
    unlocked: true,
    sessions,
    targets: [],
    foremen: [],
    researchClis: { sample: 'claude' },
    researchModels: { sample: 'claude-4' },
    models: { sample: { claude: ['claude-4'], codex: ['gpt-5'] } },
    efforts: {},
    ...extra,
  });
}

async function openChatSession(page, sid = 'term-1') {
  const row = page.doc.querySelector(`#srail-list .sitem[data-session-id="${sid}"]`);
  assert.ok(row, `expected rail row for ${sid}`);
  row.click();
  await settle();
  await settle();
  const chatBtn = page.doc.querySelector('#view-toggle button[data-view-mode="chat"]');
  assert.ok(chatBtn, 'expected chat view toggle button');
  chatBtn.click();
  await settle();
  await settle();
}

test('pure rules: detectActiveTrigger, file/skill insertion, keyboard inset, and handoff blocking', async () => {
  // Catches broken @ / / token detection, non-backticked file paths, or unverified slash insertion.
  const page = await bootTerminalPage({
    fetchHandler: () => capResp([baseSession()]),
  });
  try {
    const P = page.w.DASH_TERM_PICKERS;
    assert.deepEqual({ ...P.detectActiveTrigger('look @src/vi', 12) }, {
      kind: 'file', triggerChar: '@', start: 5, end: 12, query: 'src/vi',
    });
    assert.deepEqual({ ...P.detectActiveTrigger('/rev', 4) }, {
      kind: 'command', triggerChar: '/', start: 0, end: 4, query: 'rev',
    });
    assert.equal(P.detectActiveTrigger('a@example.com', 13), null);
    assert.equal(P.formatFileInsertion('src/view.js'), '`src/view.js`');
    assert.equal(P.formatFileInsertion('src/`bad`\n.js'), '`src/bad.js`');
    assert.equal(
      P.formatCommandInsertion({ kind: 'command', name: 'review', native: true, insert: '/review' }),
      '/review',
    );
    assert.equal(
      P.formatCommandInsertion({ kind: 'skill', name: 'deploy', native: true, insert: '$deploy' }),
      '$deploy',
    );
    assert.equal(
      P.formatCommandInsertion({ kind: 'skill', name: 'deploy', native: false, insert: '/deploy', description: 'Run deploy' }),
      'Use skill deploy: Run deploy',
    );
    assert.equal(P.canRunQuickCommand({ writable: true, working: false, sendingQueued: false }), true);
    assert.equal(P.canRunQuickCommand({ writable: true, working: true, sendingQueued: false }), false);
    assert.equal(P.canRunQuickCommand({ writable: false, working: false, sendingQueued: false }), false);
    assert.equal(P.keyboardInsetPx({ innerHeight: 844, visualViewport: { height: 520, offsetTop: 0 } }), 324);

    const H = page.w.DASH_TERM_HANDOFF;
    assert.match(H.handoffBlockedReason(baseSession(), 'working'), /busy/i);
    assert.match(H.handoffBlockedReason(baseSession({ id: 'host-abc', kind: 'shell-host' }), 'idle'), /remote/i);
    assert.equal(H.handoffBlockedReason(baseSession(), 'idle'), '');
  } finally {
    page.close();
  }
});

test('@ files and / skills pickers insert backticked paths, native triggers, and prose fallbacks without synthetic Escape', async () => {
  // Catches missing backticks, slash insertion on unverified skills, Enter submitting instead of picking, or Escape sent.
  const sent = [];
  const suggestUrls = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') return capResp([baseSession()], { mode: 'admin-mfa' });
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/term-1/suggest')) {
        suggestUrls.push(url);
        if (url.includes('kind=file')) {
          return jsonResp({
            kind: 'file',
            items: [{ value: 'src/view.js', label: 'src/view.js', path: 'src/view.js' }],
            truncated: false,
          });
        }
        return jsonResp({
          kind: 'command',
          items: [
            { name: 'review', label: '/review', kind: 'command', native: true, insert: '/review', description: 'Code review' },
            { name: 'audit', label: 'audit', kind: 'skill', native: false, insert: 'Use skill audit: Run audit', description: 'Run audit' },
          ],
          truncated: false,
        });
      }
      if (url === '/api/terms/term-1/chat/send' && method === 'POST') {
        sent.push(JSON.parse(opts.body));
        return jsonResp({ submitted: true });
      }
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const input = page.doc.querySelector('.chat-input');
    assert.ok(input);

    // Type @view and pick via Enter: must insert backticked path and NOT send message.
    input.value = 'check @view';
    input.setSelectionRange(11, 11);
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    await settle();
    assert.ok(suggestUrls.some((u) => u.includes('kind=file') && u.includes('q=view')));
    assert.equal(page.doc.querySelector('.chat-picker-pop').hidden, false);

    const enterEv = new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
    input.dispatchEvent(enterEv);
    await settle();
    assert.equal(input.value, 'check `src/view.js` ');
    assert.equal(sent.length, 0);

    // Open / Skills button and pick native item.
    page.doc.querySelector('.chat-skills-btn').click();
    await settle();
    const skillRows = page.doc.querySelectorAll('.chat-picker-pop .chat-picker-row');
    assert.equal(skillRows.length, 2);
    skillRows[0].querySelector('.chat-picker-item-btn').click();
    await settle();
    assert.match(input.value, /\/review /);

    // Open / Skills again and pick unverified prose fallback item.
    page.doc.querySelector('.chat-skills-btn').click();
    await settle();
    const rows2 = page.doc.querySelectorAll('.chat-picker-pop .chat-picker-row');
    rows2[1].querySelector('.chat-picker-item-btn').click();
    await settle();
    assert.match(input.value, /Use skill audit: Run audit/);
    assert.equal(sent.length, 0);
    // No synthetic Escape key sent to WS.
    for (const ws of page.sockets) {
      assert.equal(ws.sent.some((m) => typeof m === 'string' && m.includes('\\u001b')), false);
    }
  } finally {
    page.close();
  }
});

test('Quick Commands supports Insert, 1-tap Run preserving draft, busy-turn disable, and inline CRUD persistence', async () => {
  // Catches Quick Commands Run discarding unsent draft, running while busy, or failing to persist PUT /api/terms/commands.
  let globalCmds = [{ id: 'g1', label: 'Check diff', text: 'git diff --stat' }];
  let repoCmds = [{ id: 'r1', label: 'Run tests', text: 'npm test' }];
  const sent = [];
  const puts = [];
  let sessionState = 'idle';

  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') return capResp([baseSession({ agentState: sessionState })]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/commands') && method === 'GET') {
        return jsonResp({ user: 'local', repo: 'sample', global: globalCmds, repoCommands: repoCmds });
      }
      if (url.startsWith('/api/terms/commands') && method === 'PUT') {
        const body = JSON.parse(opts.body);
        puts.push(body);
        if (body.global) globalCmds = body.global;
        if (body.repoCommands) repoCmds = body.repoCommands;
        return jsonResp({ user: 'local', repo: 'sample', global: globalCmds, repoCommands: repoCmds });
      }
      if (url === '/api/terms/term-1/chat/send' && method === 'POST') {
        sent.push(JSON.parse(opts.body));
        return jsonResp({ submitted: true });
      }
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const input = page.doc.querySelector('.chat-input');
    input.value = 'unsent draft ';
    input.setSelectionRange(input.value.length, input.value.length);
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));

    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    const pop = page.doc.querySelector('.chat-picker-pop');
    assert.equal(pop.hidden, false);

    // 1-tap Run sends immediately without overwriting the unsent draft.
    pop.querySelector('.chat-picker-row[data-command-id="g1"] .chat-cmd-run').click();
    await settle();
    assert.equal(sent.length, 1);
    assert.equal(sent[0].text, 'git diff --stat');
    assert.equal(input.value, 'unsent draft ');

    // Insert appends to draft without sending.
    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    pop.querySelector('.chat-picker-row[data-command-id="r1"] .chat-cmd-insert').click();
    await settle();
    assert.equal(sent.length, 1);
    assert.match(input.value, /unsent draft npm test/);

    // Manage: add a new global command via PUT.
    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    pop.querySelector('.chat-picker-manage').click();
    await settle();
    pop.querySelector('input[aria-label="Command label"]').value = 'Audit';
    pop.querySelector('textarea[aria-label="Command text"]').value = 'run audit';
    pop.querySelector('.chat-picker-form').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.equal(puts.length, 1);
    assert.equal(puts[0].global.length, 2);
    assert.equal(puts[0].global[1].label, 'Audit');

    // Edit existing command.
    pop.querySelector('.chat-picker-row[data-command-id="g1"] button').click();
    await settle();
    const lbl = pop.querySelector('input[aria-label="Command label"]');
    lbl.value = 'Diff stat';
    pop.querySelector('.chat-picker-form').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.equal(puts.length, 2);
    assert.equal(puts[1].global.find((c) => c.id === 'g1').label, 'Diff stat');

    // Delete command.
    const row = pop.querySelector('.chat-picker-row[data-command-id="g1"]');
    row.querySelector('.btn-bad').click();
    await settle();
    assert.equal(puts.length, 3);
    assert.equal(puts[2].global.some((c) => c.id === 'g1'), false);

    // Busy turn disables Run button (even if WS drops to error while tmux reports working).
    const entryWorking = await bootTerminalPage({
      fetchHandler: (url) => {
        if (url === '/api/terms') return capResp([baseSession({ agentState: 'working' })]);
        if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
        if (url.startsWith('/api/terms/commands')) {
          return jsonResp({ user: 'local', repo: 'sample', global: [{ id: 'g1', label: 'Check', text: 'ls' }], repoCommands: [] });
        }
        return jsonResp({});
      },
    });
    try {
      await openChatSession(entryWorking);
      entryWorking.doc.querySelector('.chat-quick-btn').click();
      await settle();
      assert.equal(entryWorking.doc.querySelector('.chat-cmd-run').disabled, true);
      assert.equal(entryWorking.doc.querySelector('.chat-cmd-insert').disabled, false);
    } finally {
      entryWorking.close();
    }

    // Verify 390px mobile bottom-sheet CSS stays above soft keyboard with >= 44px touch targets.
    const css = fs.readFileSync(path.join(DASH_DIR, 'terminal-mobility.css'), 'utf8');
    assert.match(css, /bottom:\s*var\(--kbd-inset,\s*0px\)/);
    assert.match(css, /min-height:\s*44px/);
    assert.match(css, /min-width:\s*44px/);
  } finally {
    page.close();
  }
});

test('Quick Commands ignores stale fetch response after lock', async () => {
  // Catches stale async response mutating picker DOM after terminals are locked.
  const cmdDefer = deferred();
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') return capResp([baseSession()], { mode: 'admin-mfa' });
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/commands')) return cmdDefer.promise;
      if (url === '/api/terms/lock' && method === 'POST') return jsonResp({ ok: true });
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    page.doc.getElementById('btn-lock-toggle').click();
    await settle();
    cmdDefer.resolve(jsonResp({ user: 'local', repo: 'sample', global: [{ id: 'x', label: 'Stale', text: 'bad' }], repoCommands: [] }));
    await settle();
    assert.equal(page.doc.querySelector('.chat-picker-row[data-command-id="x"]'), null);
  } finally {
    page.close();
  }
});

test('Session History search loads /me lazily, enforces All repo visibility, and wires Open live / Resume / Start fresh / Copy prompt', async () => {
  // Catches eager /me calls on boot, All repo shown to non-admin member, or Resume offered on missing folder.
  let meRole = 'member';
  let meLocal = false;
  let clipboardText = '';
  const searchUrls = [];
  const resumed = [];
  const created = [];

  const historyItems = [
    {
      ref: 'ms_live', cli: 'claude', lane: 'lane-research', project: 'sample',
      title: 'Live audit', snippet: 'checking focus', lastSeen: new Date().toISOString(),
      capability: 'live', live: true, liveSessionId: 'term-1',
    },
    {
      ref: 'ms_res', cli: 'codex', lane: 'lane-fast', project: 'sample',
      title: 'Retry backoff', snippet: 'jitter added', lastSeen: new Date(Date.now() - 7200_000).toISOString(),
      capability: 'resumable', resumable: true,
    },
    {
      ref: 'ms_miss', cli: 'opencode', lane: 'lane-fast', project: 'sample',
      title: 'Deleted tree', worktree: '/tmp/gone-wt', lastSeen: new Date(Date.now() - 9000_000).toISOString(),
      capability: 'folder-missing', folderMissing: true,
    },
  ];

  const runScenario = async (role, local) => {
    meRole = role;
    meLocal = local;
    searchUrls.length = 0;
    const page = await bootTerminalPage({
      clipboard: { writeText: async (t) => { clipboardText = t; } },
      fetchHandler: (url, opts) => {
        const method = (opts.method || 'GET').toUpperCase();
        if (url === '/api/terms' && method === 'GET') return capResp([baseSession()]);
        if (url === '/me') return jsonResp({ user: meRole, role: meRole, local: meLocal });
        if (url.startsWith('/api/terms/history/search')) {
          searchUrls.push(url);
          return jsonResp({ scope: 'managed', items: historyItems, truncated: false, scanned: 3 });
        }
        if (url === '/api/terms/history/ms_res/resume' && method === 'POST') {
          resumed.push(url);
          return jsonResp(baseSession({ id: 'term-resumed', cli: 'codex', label: 'sample (codex resumed)' }), 201);
        }
        if (url === '/api/terms' && method === 'POST') {
          created.push(JSON.parse(opts.body));
          return jsonResp(baseSession({ id: 'term-fresh', cli: 'codex' }), 201);
        }
        return jsonResp({});
      },
    });
    try {
      // No eager /me fetch on initial unlocked boot.
      assert.equal(page.calls.filter((c) => c.url === '/me').length, 0);

      page.doc.getElementById('btn-rail-history').click();
      await settle();
      await settle();
      assert.equal(page.calls.filter((c) => c.url === '/me').length, 1);
      assert.equal(page.doc.getElementById('srail-hist').hidden, false);

      const allBtn = page.doc.getElementById('srail-hist-all');
      if (role === 'member' && !local) {
        assert.equal(allBtn.hidden, true);
      } else {
        assert.equal(allBtn.hidden, false);
        allBtn.click();
        await settle();
        assert.ok(searchUrls.some((u) => u.includes('scope=all')));

        const liveCard = page.doc.querySelector('.srail-hist-item[data-history-ref="ms_live"]');
        assert.match(liveCard.textContent, /Open live/);
        assert.match(liveCard.textContent, /Copy prompt/);
        liveCard.querySelectorAll('button')[1].click();
        await settle();
        assert.match(clipboardText, /Live audit/);

        const missCard = page.doc.querySelector('.srail-hist-item[data-history-ref="ms_miss"]');
        assert.match(missCard.textContent, /Original folder is missing: \/tmp\/gone-wt/);
        assert.doesNotMatch(missCard.textContent, /Resume/);

        const resCard = page.doc.querySelector('.srail-hist-item[data-history-ref="ms_res"]');
        resCard.querySelector('.btn-ok').click();
        await settle();
        await settle();
        assert.deepEqual(resumed, ['/api/terms/history/ms_res/resume']);

        // Start fresh with context creates a session via POST /api/terms.
        const resCardAfter = page.doc.querySelector('.srail-hist-item[data-history-ref="ms_res"]');
        assert.ok(resCardAfter);
        const freshBtn = [...resCardAfter.querySelectorAll('button')].find((b) => b.textContent === 'Start fresh with context');
        assert.ok(freshBtn);
        freshBtn.click();
        await settle();
        await settle();
        assert.equal(created.length, 1);
        assert.equal(created[0].repo, 'sample');
        assert.equal(created[0].cli, 'codex');
      }
    } finally {
      page.close();
    }
  };

  await runScenario('member', false);
  await runScenario('admin', true);
});

test('Continue in… dialog shows editable brief, Research newer-main warning, refuses busy turn, and launches target CLI', async () => {
  // Catches handoff bypassing busy refusal, losing edited brief, or hiding Research newer-main warning.
  const handoffCalls = [];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') {
        return capResp([
          baseSession({ id: 'term-1', agentState: 'idle' }),
          baseSession({ id: 'term-2', kind: 'lane-research', cli: 'codex', agentState: 'working' }),
        ]);
      }
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.endsWith('/handoff') && method === 'POST') {
        const body = JSON.parse(opts.body);
        handoffCalls.push({ url, body });
        if (body.preview) {
          return jsonResp({
            preview: true,
            targetCli: body.targetCli,
            targetLane: body.targetLane,
            packet: { repo: 'sample', gitSha: 'abcdef1234567890', changedFiles: ['M a.js'] },
            brief: '# Handoff brief\nOriginal text',
            warnings: body.targetLane === 'lane-research' ? ['Research startup moves to main at 999999999999.'] : [],
          });
        }
        if (url.includes('term-2')) return textResp('source session is busy', 409);
        return jsonResp({
          session: baseSession({ id: 'term-new', cli: body.targetCli, label: `sample (${body.targetCli})` }),
          staged: true,
          warnings: [],
        }, 201);
      }
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page, 'term-1');
    page.doc.querySelector('.chat-handoff-btn').click();
    await settle();
    await settle();

    const modal = page.doc.getElementById('modal-handoff');
    assert.equal(modal.hidden, false);
    const brief = page.doc.getElementById('handoff-brief');
    assert.equal(brief.value, '# Handoff brief\nOriginal text');

    // Switching lane to Research shows newer-main warning while preserving edited brief.
    brief.value = '# Edited brief';
    brief.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    const laneSel = page.doc.getElementById('handoff-lane');
    laneSel.value = 'lane-research';
    laneSel.dispatchEvent(new page.w.Event('change', { bubbles: true }));
    await settle();
    assert.equal(brief.value, '# Edited brief');
    assert.match(page.doc.getElementById('handoff-warnings').textContent, /Research startup moves to main/);

    // Submit sends edited brief and activates target session.
    page.doc.getElementById('form-handoff').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    await settle();
    const launch = handoffCalls.find((c) => !c.body.preview);
    assert.ok(launch);
    assert.equal(launch.body.brief, '# Edited brief');
    assert.equal(modal.hidden, true);

    // Split pane menu keeps #pane-menu-rename first and includes #pane-menu-handoff.
    page.doc.querySelector('#srail-list .sitem[data-session-id="term-2"]').click();
    await settle();
    await settle();
    page.doc.getElementById('btn-split').click();
    await settle();
    const busyMenuBtn = page.doc.querySelector('.pane[data-session-id="term-2"] .pane-act-menu');
    assert.ok(busyMenuBtn);
    busyMenuBtn.click();
    await settle();
    assert.equal(page.doc.getElementById('pane-menu').querySelector('button[role="menuitem"]').id, 'pane-menu-rename');
    assert.ok(page.doc.getElementById('pane-menu-handoff'));

    // Opening Continue in… on busy term-2 shows blocked warning and disables submit.
    page.doc.getElementById('pane-menu-handoff').click();
    await settle();
    assert.match(page.doc.getElementById('handoff-blocked').textContent, /busy/i);
    assert.equal(page.doc.getElementById('handoff-submit').disabled, true);
    page.doc.getElementById('handoff-close').click();
    await settle();

    // Server 409 conflict on launch keeps modal open and surfaces exact error inline.
    page.w.fetch = async (url, opts = {}) => {
      if (url.endsWith('/handoff') && (opts.method || '').toUpperCase() === 'POST') {
        const b = JSON.parse(opts.body);
        if (b.preview) {
          return jsonResp({ preview: true, packet: { repo: 'sample', gitSha: 'abc', changedFiles: [] }, brief: 'b', warnings: [] });
        }
        return textResp('Fast lane for sample already has an active session (term-1)', 409);
      }
      return jsonResp({});
    };
    const otherPaneBtn = [...page.doc.querySelectorAll('.pane .pane-act-menu')]
      .find((b) => b.closest('.pane').dataset.sessionId !== 'term-2' && !b.closest('.pane').hidden);
    assert.ok(otherPaneBtn);
    otherPaneBtn.click();
    await settle();
    page.doc.getElementById('pane-menu-handoff').click();
    await settle();
    page.doc.getElementById('form-handoff').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.equal(modal.hidden, false);
    assert.match(page.doc.getElementById('handoff-error').textContent, /Fast lane for sample already has an active session/);
  } finally {
    page.close();
  }
});

test('E1: buildFreshSessionPayload reuses buildStartFreshPayload, handles shell-host/shell, and reads researchModels string', async () => {
  // Catches E1: shell-host posting lane-fast 400, shell offering Start fresh, or researchModels[repo][cli] returning undefined.
  const page = await bootTerminalPage({
    fetchHandler: (url) => {
      if (url === '/api/terms') return capResp([baseSession()]);
      return jsonResp({});
    },
  });
  try {
    const H = page.w.DASH_TERM_HISTORY_SEARCH;
    const state = { researchClis: { sample: 'claude' }, researchModels: { sample: 'claude-4' } };
    assert.deepEqual(
      { ...H.buildFreshSessionPayload(state, { lane: 'shell-host', cli: 'shell-host', project: 'sample' }) },
      { kind: 'shell-host', repo: 'sample' },
    );
    assert.deepEqual(
      { ...H.buildFreshSessionPayload(state, { lane: 'shell-local', cli: 'shell-local', project: 'sample' }) },
      { kind: 'shell-local', repo: 'sample' },
    );
    assert.equal(
      H.buildFreshSessionPayload(state, { lane: 'shell', cli: 'shell', project: 'sample' }),
      null,
    );
    assert.equal(
      H.buildFreshSessionPayload(state, { lane: 'external', cli: 'shell', project: 'sample' }),
      null,
    );
    assert.deepEqual(
      { ...H.buildFreshSessionPayload(state, { lane: 'lane-research', cli: 'claude', project: 'sample' }) },
      { kind: 'lane-research', repo: 'sample', cli: 'claude', model: 'claude-4' },
    );
    assert.deepEqual(
      { ...H.buildFreshSessionPayload(state, { lane: 'lane-research', cli: 'codex', project: 'sample' }) },
      { kind: 'lane-research', repo: 'sample', cli: 'codex' },
    );
    assert.equal(
      H.capabilityActions({ lane: 'shell', cli: 'shell', project: 'sample', capability: 'fresh-only' }).actions.includes('start-fresh'),
      false,
    );
  } finally {
    page.close();
  }
});

test('E2 & E4: native / command before whitespace stays closed, and filterInput handles Arrow/Enter/Escape keys', async () => {
  // Catches E2 (re-opening / picker after inserting /review before newline, trapping Enter) and E4 (filterInput missing keydown).
  const sent = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') return capResp([baseSession()]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/term-1/suggest')) {
        if (url.includes('kind=file')) {
          return jsonResp({
            kind: 'file',
            items: [
              { value: 'a.js', label: 'a.js', path: 'a.js' },
              { value: 'b.js', label: 'b.js', path: 'b.js' },
            ],
            truncated: false,
          });
        }
        return jsonResp({
          kind: 'command',
          items: [{ name: 'review', label: '/review', kind: 'command', native: true, insert: '/review', description: 'Code review' }],
          truncated: false,
        });
      }
      if (url === '/api/terms/term-1/chat/send' && method === 'POST') {
        sent.push(JSON.parse(opts.body));
        return jsonResp({ submitted: true });
      }
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const input = page.doc.querySelector('.chat-input');
    const pop = page.doc.querySelector('.chat-picker-pop');

    // E2: /rev\ncheck PR with caret at 4 -> Enter picks /review, picker closes and stays closed, next Enter sends.
    input.value = '/rev\ncheck PR';
    input.setSelectionRange(4, 4);
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    await settle();
    assert.equal(pop.hidden, false);
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    await settle();
    assert.equal(input.value, '/review\ncheck PR');
    assert.equal(pop.hidden, true);
    assert.equal(sent.length, 0);
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    await settle();
    assert.equal(sent.length, 1);
    assert.equal(sent[0].text, '/review\ncheck PR');

    // E4: ArrowDown + Enter inside .chat-picker-filter picks second file; Escape closes popover.
    input.value = '';
    page.doc.querySelector('.chat-files-btn').click();
    await settle();
    const filterInput = pop.querySelector('.chat-picker-filter');
    filterInput.focus();
    filterInput.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }));
    await settle();
    assert.ok(pop.querySelector('.chat-picker-row[data-picker-index="1"]').classList.contains('active'));
    filterInput.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    await settle();
    assert.equal(input.value, '`b.js` ');
    assert.equal(pop.hidden, true);

    page.doc.querySelector('.chat-files-btn').click();
    await settle();
    filterInput.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    await settle();
    assert.equal(pop.hidden, true);
  } finally {
    page.close();
  }
});

test('a picker closed with no choice clears the highlight and aria-expanded of its button', async () => {
  // Catches a close that hides the popover but leaves class `on` and aria-expanded="true" on the button that opened it.
  const page = await bootTerminalPage({
    fetchHandler: (url) => {
      // chatSupported lets the page enter Chat: the page's Escape reaches a picker only there.
      if (url === '/api/terms') return capResp([baseSession({ chatSupported: true })]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/term-1/suggest')) return jsonResp({ items: [], truncated: false });
      if (url.startsWith('/api/terms/commands')) return jsonResp({ global: [], repoCommands: [] });
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const pop = page.doc.querySelector('.chat-picker-pop');
    const closers = {
      'second click': (btn) => btn.click(),
      'Close button': () => pop.querySelector('.chat-picker-close').click(),
      Escape: (btn) => btn.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })),
    };
    for (const selector of ['.chat-files-btn', '.chat-skills-btn', '.chat-commands-btn', '.chat-quick-btn']) {
      const btn = page.doc.querySelector(selector);
      for (const [how, closePicker] of Object.entries(closers)) {
        const at = `${selector}, ${how}`;
        btn.click();
        await settle();
        assert.equal(pop.hidden, false, `${at}: picker opens`);
        assert.equal(btn.classList.contains('on'), true, `${at}: highlighted while open`);
        assert.equal(btn.getAttribute('aria-expanded'), 'true', `${at}: expanded while open`);
        closePicker(btn);
        await settle();
        assert.equal(pop.hidden, true, `${at}: picker closes`);
        assert.equal(btn.classList.contains('on'), false, `${at}: highlight cleared`);
        assert.equal(btn.getAttribute('aria-expanded'), 'false', `${at}: aria-expanded cleared`);
      }
    }
  } finally {
    page.close();
  }
});

test('/ Commands lists the CLI commands, shows a slow or failed read, and inserts a choice without sending it', async () => {
  // Catches a choice that sends, a native badge, a button left highlighted, no Try again after a failed read, a list in
  // place of the reason, and Enter picking a row of the picker or the filter before while a request runs.
  const sent = [];
  const reads = [];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms') return capResp([baseSession()], { mode: 'admin-mfa' });
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/term-1/suggest?kind=builtin')) {
        const read = deferred();
        reads.push({ url, ...read });
        return read.promise;
      }
      if (url.startsWith('/api/terms/term-1/suggest')) {
        return jsonResp({ items: [{ name: 'audit', kind: 'skill', native: true, insert: '/audit' }], truncated: false });
      }
      if (url === '/api/terms/term-1/chat/send') sent.push(opts.body);
      return jsonResp({});
    },
  });
  const list = jsonResp({
    kind: 'builtin',
    items: [
      { name: 'model', label: '/model', kind: 'command', native: true, insert: '/model', description: 'Switch model' },
      { name: 'compact', label: '/compact', kind: 'command', native: true, insert: '/compact', description: 'Compact' },
    ],
    truncated: false,
  });
  try {
    await openChatSession(page);
    const input = page.doc.querySelector('.chat-input');
    const pop = page.doc.querySelector('.chat-picker-pop');
    const filter = pop.querySelector('.chat-picker-filter');
    const btn = page.doc.querySelector('.chat-commands-btn');
    const press = (el, key) => el.dispatchEvent(new page.w.KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }));
    assert.equal(btn.textContent, '/ Commands');
    assert.equal(btn.previousElementSibling, page.doc.querySelector('.chat-skills-btn'));

    page.doc.querySelector('.chat-skills-btn').click();
    await settle();
    btn.click();
    await settle();
    assert.equal(pop.querySelector('.chat-picker-head strong').textContent, '/ Commands of Claude Code');
    assert.equal(filter.placeholder, 'Filter commands…');
    assert.equal(pop.querySelector('.chat-picker-body').textContent, 'Reading the commands of Claude Code…');
    press(filter, 'Enter');
    assert.equal(input.value, '', 'Enter during the read picks nothing');

    reads[0].resolve({ ok: false, status: 502, headers: new Map(), text: async () => 'the CLI ended early' });
    await settle();
    assert.equal(pop.querySelector('.chat-picker-err').textContent, 'the CLI ended early');
    assert.equal(pop.querySelectorAll('.chat-picker-row').length, 0);
    pop.querySelector('.chat-picker-retry').click();
    await settle();
    assert.equal(reads.length, 2);
    assert.equal(pop.querySelector('.chat-picker-err').hidden, true);
    reads[1].resolve(list);
    await settle();
    const rows = [...pop.querySelectorAll('.chat-picker-row')];
    assert.deepEqual(rows.map((r) => r.querySelector('.chat-picker-label').textContent), ['/model', '/compact']);
    assert.equal(rows[0].querySelector('.chat-picker-desc').textContent, 'Switch model');
    assert.equal(pop.querySelector('.chip'), null, 'no native badge');
    rows[0].querySelector('.chat-picker-item-btn').click();
    await settle();
    assert.equal(input.value, '/model ');
    assert.equal(btn.getAttribute('aria-expanded'), 'false');

    input.value = '';
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    btn.click();
    await settle();
    reads[2].resolve(list);
    await settle();
    filter.value = 'comp';
    filter.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    await settle();
    assert.match(reads[3].url, /kind=builtin&q=comp$/);
    press(filter, 'Enter');
    assert.equal(input.value, '', 'Enter picks no row of the filter before');
    assert.equal(pop.hidden, false);
    reads[3].resolve(list);
    await settle();
    press(filter, 'ArrowDown');
    press(filter, 'Enter');
    await settle();
    assert.equal(input.value, '/compact ');
    assert.equal(sent.length, 0);
  } finally {
    page.close();
  }
});

test('Enter sends the typed text while @ Files or / Skills loads its first rows, and picks no row of the filter before', async () => {
  // Catches a loading guard that swallows Enter when the picker has no rows yet, or one that lets Enter pick a hidden old row.
  const sent = [];
  const reads = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      if (url === '/api/terms') return capResp([baseSession()]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/term-1/suggest')) {
        const read = deferred();
        reads.push({ url, ...read });
        return read.promise;
      }
      if (url === '/api/terms/term-1/chat/send') {
        sent.push(JSON.parse(opts.body).text);
        return jsonResp({ submitted: true });
      }
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const input = page.doc.querySelector('.chat-input');
    const type = async (text) => {
      input.value = text;
      input.setSelectionRange(text.length, text.length);
      input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
      await settle();
    };
    const enter = async () => {
      input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
      await settle();
    };

    await type('check @src');
    assert.match(reads.at(-1).url, /kind=file&q=src$/);
    await enter();
    assert.deepEqual(sent, ['check @src']);

    await type('/rev');
    assert.match(reads.at(-1).url, /kind=command&q=rev$/);
    await enter();
    // The first turn still runs, so the composer queues this one.
    assert.equal(input.value, '');
    assert.match(page.doc.querySelector('.chat-queue').textContent, /\/rev/);

    await type('see @a');
    reads.at(-1).resolve(jsonResp({ kind: 'file', items: [{ value: 'a.js', label: 'a.js', path: 'a.js' }], truncated: false }));
    await settle();
    await type('see @ab');
    await enter();
    assert.equal(input.value, 'see @ab', 'Enter picks no row of the filter before');
    assert.equal(sent.length, 1);

    // Catches rows of / Commands kept as rows of @ Files, which swallow Enter before the first file rows.
    await type('check ');
    page.doc.querySelector('.chat-commands-btn').click();
    await settle();
    assert.match(reads.at(-1).url, /kind=builtin/);
    reads.at(-1).resolve(jsonResp({ kind: 'builtin', items: [{ name: 'model', label: '/model', kind: 'command', native: true, insert: '/model' }], truncated: false }));
    await settle();
    assert.equal(page.doc.querySelectorAll('.chat-picker-row').length, 1);
    await type('check @lib');
    assert.match(reads.at(-1).url, /kind=file&q=lib$/);
    await enter();
    assert.equal(input.value, '');
    assert.match(page.doc.querySelector('.chat-queue').textContent, /check @lib/);
  } finally {
    page.close();
  }
});

test('the phone sheet ends above the button row, so a second tap reaches the button that opened it', async () => {
  // Catches a sheet over its own button, and one left behind when the row moves after the keyboard's resize event.
  // jsdom has no layout: the case gives the row's place and checks the two values that place the sheet.
  let vv;
  let moved;
  let rowTop = 700;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (url) => {
      if (url === '/api/terms') return capResp([baseSession()], { mode: 'admin-mfa' });
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      return jsonResp({ items: [], truncated: false });
    },
    setup: (w) => {
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
      w.scrollTo = () => {};
      vv = makeFakeVisualViewport(w, { height: 844 });
    },
  });
  try {
    await openChatSession(page);
    page.w.ResizeObserver = class {
      constructor(fn) { moved = fn; }
      observe() {}
      disconnect() { moved = null; }
    };
    const pop = page.doc.querySelector('.chat-picker-pop');
    const btn = page.doc.querySelector('.chat-commands-btn');
    btn.parentNode.getBoundingClientRect = () => ({ top: rowTop, height: 92 });
    const place = () => ['--kbd-inset', '--picker-vvh'].map((name) => pop.style.getPropertyValue(name));
    btn.click();
    await settle();
    assert.deepEqual(place(), ['144px', '700px']);
    vv.height = 500;
    vv.emit('resize');
    assert.deepEqual(place(), ['344px', '500px'], 'the keyboard still covers the row');
    rowTop = 356;
    moved();
    assert.deepEqual(place(), ['488px', '356px'], 'the page moved the row above the keyboard');
    btn.click();
    assert.equal(pop.hidden, true);
    assert.equal(moved, null, 'the closed sheet watches nothing');
  } finally {
    page.close();
  }
});

test('E3: closing Quick Commands while PUT is in flight does not stick quickSaving true', async () => {
  // Catches E3: early return on reqSeq leaving quickSaving=true and buttons permanently disabled after close+reopen.
  const putDefer = deferred();
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms') return capResp([baseSession()]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      if (url.startsWith('/api/terms/commands') && method === 'GET') {
        return jsonResp({ user: 'local', repo: 'sample', global: [{ id: 'g1', label: 'Status', text: 'git status' }], repoCommands: [] });
      }
      if (url.startsWith('/api/terms/commands') && method === 'PUT') return putDefer.promise;
      return jsonResp({});
    },
  });
  try {
    await openChatSession(page);
    const pop = page.doc.querySelector('.chat-picker-pop');
    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    pop.querySelector('.chat-picker-manage').click();
    await settle();
    pop.querySelector('.chat-picker-row[data-command-id="g1"] .btn-bad').click();
    await settle();
    assert.equal(pop.querySelector('.chat-cmd-save').disabled, true);

    // Close picker before PUT finishes, then resolve PUT.
    pop.querySelector('.chat-picker-close').click();
    await settle();
    putDefer.resolve(jsonResp({ user: 'local', repo: 'sample', global: [], repoCommands: [] }));
    await settle();

    // Reopen Quick Commands -> Manage: Add command button must be enabled again.
    page.doc.querySelector('.chat-quick-btn').click();
    await settle();
    pop.querySelector('.chat-picker-manage').click();
    await settle();
    assert.equal(pop.querySelector('.chat-cmd-save').disabled, false);
  } finally {
    page.close();
  }
});

// Boots a phone page with one saved command and opens Quick Commands. resize(height) and poll(agentState) cause the
// renders of the real page; putReplies answers each save in turn.
async function openQuickOnPhone(putReplies = []) {
  let agentState = 'idle';
  let vv = null;
  let pollFn = null;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url.startsWith('/api/terms/commands')) {
        if (method === 'PUT') return putReplies.shift();
        return jsonResp({ global: [{ id: 'g1', label: 'Status', text: 'git status' }], repoCommands: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok-1', sessionId: 'term-1', expiresIn: 15 });
      // chatSupported: a field in a hidden Chat pane cannot take the focus.
      if (url === '/api/terms' || url === '/api/terms?state=1') return capResp([baseSession({ agentState, chatSupported: true })]);
      if (url.includes('/chat?')) return jsonResp({ events: [], cursor: 'c1', hasMore: false, beforeCursor: null });
      return jsonResp({});
    },
    setup: (w) => {
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
      w.scrollTo = () => {};
      vv = makeFakeVisualViewport(w, { height: 844 });
      const realSetInterval = w.setInterval.bind(w);
      w.setInterval = (fn, ms, ...args) => {
        if (ms !== 5000) return realSetInterval(fn, ms, ...args);
        pollFn = fn;
        return 0;
      };
    },
  });
  await openChatSession(page);
  page.sockets[0].open(); // the page shows an agent state only for a connected session
  page.doc.querySelector('.chat-quick-btn').click();
  await settle();
  const timers = installFakeTimers(page.w);
  return {
    page,
    pop: page.doc.querySelector('.chat-picker-pop'),
    resize(height) {
      vv.height = height;
      vv.emit('resize');
      timers.flush(150);
    },
    async poll(next) {
      agentState = next;
      await pollFn();
      await settle();
    },
  };
}

test('Quick Commands form keeps its focused field, text and caret when the keyboard resizes the page or the agent state changes', async () => {
  // Catches a render from outside the picker that replaces the open form, so the phone keyboard closes at once.
  const { page, pop, resize, poll } = await openQuickOnPhone();
  try {
    assert.equal(pop.querySelector('.chat-cmd-run').disabled, false);
    await poll('working');
    assert.equal(pop.querySelector('.chat-cmd-run').disabled, true, 'the state change reaches the open picker');
    pop.querySelector('.chat-picker-manage').click();

    let height = 844;
    let agentState = 'working';
    for (const selector of ['input[aria-label="Command label"]', 'textarea[aria-label="Command text"]']) {
      const field = pop.querySelector(selector);
      field.focus();
      field.value = 'typed text';
      field.dispatchEvent(new page.w.Event('input', { bubbles: true }));
      field.setSelectionRange(3, 3);
      const check = (how) => {
        assert.equal(pop.querySelector(selector), field, `${selector}, ${how}: same element`);
        assert.equal(page.doc.activeElement, field, `${selector}, ${how}: focus`);
        assert.equal(field.value, 'typed text', `${selector}, ${how}: text`);
        assert.equal(field.selectionStart, 3, `${selector}, ${how}: caret`);
      };
      height = height === 844 ? 480 : 844;
      check('before a render');
      resize(height);
      check('viewport resize');
      assert.equal(pop.style.getPropertyValue('--picker-vvh'), `${height}px`, 'the sheet fits in the visible height');
      agentState = agentState === 'idle' ? 'working' : 'idle';
      await poll(agentState);
      check('agent state change');
    }

    // Done closes the form, and the rows show the present state of Run.
    pop.querySelector('.chat-picker-manage').click();
    assert.equal(pop.querySelector('.chat-picker-form'), null);
    assert.equal(pop.querySelector('.chat-cmd-run').disabled, agentState === 'working');
  } finally {
    page.close();
  }
});

test('Quick Commands form keeps its fields after a failed validation and a failed save, and is new after a save or an edit change', async () => {
  // Catches an error that replaces the typed fields, and a kept form that shows the old command after a save or Edit.
  const { page, pop } = await openQuickOnPhone([
    textResp('disk full', 500),
    jsonResp({ global: [{ id: 'g2', label: 'Audit', text: 'run audit' }], repoCommands: [] }),
  ]);
  try {
    pop.querySelector('.chat-picker-manage').click();
    const label = () => pop.querySelector('input[aria-label="Command label"]');
    const text = () => pop.querySelector('textarea[aria-label="Command text"]');
    const err = () => pop.querySelector('.chat-picker-form .chat-picker-err');
    const type = (el, value) => {
      el.value = value;
      el.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    };
    const submit = async () => {
      pop.querySelector('.chat-picker-form').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
      await settle();
    };
    const fields = [label(), text()];

    type(label(), 'Audit');
    await submit();
    assert.equal(err().hidden, false);
    assert.notEqual(err().textContent, '');
    assert.deepEqual([label() === fields[0], text() === fields[1], label().value], [true, true, 'Audit']);

    type(text(), 'run audit');
    await submit();
    assert.equal(err().textContent, 'disk full');
    assert.equal(pop.querySelector('.chat-cmd-save').disabled, false, 'a failed save can be tried again');
    assert.deepEqual([label() === fields[0], text() === fields[1]], [true, true]);
    assert.deepEqual([label().value, text().value], ['Audit', 'run audit']);

    await submit();
    assert.equal(err().hidden, true);
    assert.deepEqual([label().value, text().value], ['', '']);
    assert.ok(pop.querySelector('.chat-picker-row[data-command-id="g2"]'), 'the saved command is in the list');

    pop.querySelector('.chat-picker-row[data-command-id="g2"] button').click();
    assert.deepEqual([label().value, text().value], ['Audit', 'run audit']);
    assert.equal(pop.querySelector('.chat-cmd-save').textContent, 'Save changes');
    [...pop.querySelectorAll('.chat-picker-form button')].find((b) => b.textContent === 'Cancel edit').click();
    assert.deepEqual([label().value, text().value], ['', '']);
    assert.equal(pop.querySelectorAll('.chat-picker-form').length, 1);
  } finally {
    page.close();
  }
});

test('the picker filter and the Quick Commands form fields have a 16px font on touch screens', () => {
  // Catches a font below 16px, at which iOS zooms the page in on focus. Source check: jsdom does not apply media queries.
  const css = fs.readFileSync(path.join(DASH_DIR, 'terminal-mobility.css'), 'utf8');
  const touch = css.slice(css.indexOf('@media (max-width: 660px), (pointer: coarse)'));
  const rule = [...touch.matchAll(/([^{}]+)\{([^{}]*)\}/g)].find((m) => /font-size:\s*16px/.test(m[2]));
  assert.ok(rule, 'a 16px rule in the touch media query');
  for (const selector of ['.chat-picker-filter', '.chat-picker-form input', '.chat-picker-form textarea', '.chat-picker-form select']) {
    assert.ok(rule[1].includes(selector), selector);
  }
});

test('E5 & E6: Open live primary CSS exists, handoff checks live state & lock after await, and stale resume error is ignored', async () => {
  // Catches E5 (missing .srail-hist .btn-pri) and E6 (stale session in loadPreview, post-lock loadTerms/notice in handleSubmit, stale resume catch).
  const css = fs.readFileSync(path.join(DASH_DIR, 'terminal-mobility.css'), 'utf8');
  assert.match(css, /\.srail-hist\s+\.btn-pri\s*\{[^}]*--accent/s);

  const resumeDefer = deferred();
  let searchCall = 0;

  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms' && method === 'GET') return capResp([baseSession({ id: 'term-1', agentState: 'idle' })], { mode: 'admin-mfa' });
      if (url === '/me') return jsonResp({ user: 'admin', role: 'admin', local: true });
      if (url.startsWith('/api/terms/history/search')) {
        searchCall += 1;
        return jsonResp({
          scope: 'managed',
          items: [{
            ref: 'ms_1', cli: 'codex', lane: 'lane-fast', project: 'sample',
            title: `Search ${searchCall}`, lastSeen: new Date().toISOString(),
            capability: 'resumable', resumable: true,
          }],
          truncated: false,
          scanned: 1,
        });
      }
      if (url === '/api/terms/history/ms_1/resume' && method === 'POST') return resumeDefer.promise;
      return jsonResp({});
    },
  });
  try {
    // E6b: stale resumeItem rejection after a new search must NOT write error over new results.
    page.doc.getElementById('btn-rail-history').click();
    await settle();
    await settle();
    page.doc.querySelector('.srail-hist-item[data-history-ref="ms_1"] .btn-ok').click();
    await settle();
    const searchInput = page.doc.getElementById('srail-hist-search');
    searchInput.value = 'newer query';
    searchInput.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    await settle();
    resumeDefer.reject(new Error('stale resume boom'));
    await settle();
    assert.equal(page.doc.getElementById('srail-hist-err').hidden, true);
    assert.match(page.doc.getElementById('srail-hist-list').textContent, /Search 2/);

    // E6a & E6c: direct controller checks for stale pre-await session in loadPreview and lock during activateSession.
    const H = page.w.DASH_TERM_HANDOFF;
    const byId = (id) => page.doc.getElementById(id);
    const els = H.collectHandoffEls(byId);
    const hState = {
      unlocked: true,
      unloading: false,
      openModal: null,
      activeId: 'term-1',
      sessions: [baseSession({ id: 'term-1', agentState: 'idle' })],
    };
    const previewDefer = deferred();
    const launchDefer = deferred();
    const activateDefer = deferred();
    let activateCalls = 0;
    let loadTermsCalls = 0;
    const notices = [];
    const handoff = H.createTermHandoff({
      els,
      state: hState,
      agentStateOf: (id) => (hState.sessions.find((s) => s.id === id) || {}).agentState || 'idle',
      actions: {
        setErr: (el, msg) => { el.textContent = msg; el.hidden = !msg; },
        setModalState: (modal, isOpen) => {
          modal.hidden = !isOpen;
          hState.openModal = isOpen ? modal : null;
        },
        postJson: (_url, body) => (body.preview ? previewDefer.promise : launchDefer.promise),
        activateSession: () => { activateCalls += 1; return activateDefer.promise; },
        loadTerms: async () => { loadTermsCalls += 1; },
        showNotice: (msg, sid, sticky) => { notices.push({ msg, sid, sticky }); },
      },
    });

    // E6a: session is replaced as dead while loadPreview awaits -> blocked warning shown & submit disabled.
    handoff.open('term-1', null);
    hState.sessions[0] = baseSession({ id: 'term-1', dead: true });
    previewDefer.resolve({ packet: { repo: 'sample', gitSha: 'abc', changedFiles: [] }, brief: 'b', warnings: [] });
    await settle();
    assert.match(els.handoffBlocked.textContent, /Ended sessions cannot be handed off/i);
    assert.equal(els.handoffSubmit.disabled, true);

    // E6c: locking while activateSession awaits suppresses loadTerms() and showNotice().
    hState.sessions[0] = baseSession({ id: 'term-1', dead: false, agentState: 'idle' });
    handoff.open('term-1', null);
    await settle();
    els.formHandoff.dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    launchDefer.resolve({
      session: baseSession({ id: 'term-new', cli: 'codex' }),
      sourceClosed: true,
      staged: false,
      stageError: 'should not show after lock',
    });
    await settle();
    assert.equal(activateCalls, 1);
    hState.unlocked = false;
    activateDefer.resolve();
    await settle();
    assert.equal(loadTermsCalls, 0);
    assert.equal(notices.length, 0);
  } finally {
    page.close();
  }
});

test('F1: stale resume and start-fresh responses re-enable buttons when a newer search still shows the item', async () => {
  // Catches F1: returning on seq !== reqSeq after busyRefs.delete(item.ref) without render() leaves Resume and Start fresh disabled.
  let pendingPost = null;
  let searchCall = 0;

  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms' && method === 'GET') return capResp([baseSession({ id: 'term-1', agentState: 'idle' })], { mode: 'admin-mfa' });
      if (url === '/me') return jsonResp({ user: 'admin', role: 'admin', local: true });
      if (url.startsWith('/api/terms/history/search')) {
        searchCall += 1;
        return jsonResp({
          scope: 'managed',
          items: [{
            ref: 'ms_1', cli: 'codex', lane: 'lane-fast', project: 'sample',
            title: `Search ${searchCall}`, lastSeen: new Date().toISOString(),
            capability: 'resumable', resumable: true,
          }],
          truncated: false,
          scanned: 1,
        });
      }
      if (url === '/api/terms/history/ms_1/resume' && method === 'POST') return pendingPost.promise;
      if (url === '/api/terms' && method === 'POST') return pendingPost.promise;
      return jsonResp({});
    },
  });
  try {
    const getButtons = () => {
      const card = page.doc.querySelector('.srail-hist-item[data-history-ref="ms_1"]');
      const buttons = [...card.querySelectorAll('button')];
      return {
        resume: buttons.find((b) => b.textContent === 'Resume'),
        fresh: buttons.find((b) => b.textContent === 'Start fresh with context'),
      };
    };

    page.doc.getElementById('btn-rail-history').click();
    await settle();
    await settle();

    const searchInput = page.doc.getElementById('srail-hist-search');
    const cases = [
      { label: 'resume reject', btn: 'resume', finish: (d) => d.reject(new Error('stale resume boom')) },
      { label: 'resume resolve', btn: 'resume', finish: (d) => d.resolve(jsonResp(baseSession({ id: 'term-stale-resume' }))) },
      { label: 'start-fresh reject', btn: 'fresh', finish: (d) => d.reject(new Error('stale fresh boom')) },
      { label: 'start-fresh resolve', btn: 'fresh', finish: (d) => d.resolve(jsonResp(baseSession({ id: 'term-stale-fresh' }))) },
    ];

    for (const c of cases) {
      pendingPost = deferred();
      getButtons()[c.btn].click();
      await settle();

      const expectedSearch = searchCall + 1;
      searchInput.value = `query ${expectedSearch}`;
      searchInput.dispatchEvent(new page.w.Event('input', { bubbles: true }));
      await settle();

      assert.equal(getButtons().resume.disabled, true, `${c.label}: Resume should be disabled while request is in flight`);
      assert.equal(getButtons().fresh.disabled, true, `${c.label}: Start fresh should be disabled while request is in flight`);

      c.finish(pendingPost);
      await settle();

      assert.equal(page.doc.getElementById('srail-hist-err').hidden, true, `${c.label}: stale response must not show error`);
      assert.match(page.doc.getElementById('srail-hist-list').textContent, new RegExp(`Search ${expectedSearch}`));
      assert.equal(getButtons().resume.disabled, false, `${c.label}: Resume must re-enable after stale response`);
      assert.equal(getButtons().fresh.disabled, false, `${c.label}: Start fresh must re-enable after stale response`);
    }
  } finally {
    page.close();
  }
});

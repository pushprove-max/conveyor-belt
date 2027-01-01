// SPDX-License-Identifier: Apache-2.0
// Unit tests for pure /terminal UI helpers (terminal-ui.js, window.DASH_TERM_UI, #3709).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-ui.js'), 'utf8');
const HISTORY_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-history.js'), 'utf8');
const CHAT_TIME_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-chat-time.js'), 'utf8');
const CHAT_RUN_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-chat-run.js'), 'utf8');
const PREFS_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'parts', 'ct-term-prefs.js'), 'utf8');
const CHROME_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-chrome.js'), 'utf8');
const SETUP_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-research-setup.js'), 'utf8');
const MODALS_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-modals.js'), 'utf8');
const WS_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-ws.js'), 'utf8');
const STATE_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-state.js'), 'utf8');
const PASTE_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-paste.js'), 'utf8');
const SPLIT_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-split.js'), 'utf8');
const EXITED_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-exited.js'), 'utf8');

function loadExited() {
  const window = {};
  new Function('window', PREFS_SRC)(window);
  new Function('window', SRC)(window);
  new Function('window', SETUP_SRC)(window);
  new Function('window', MODALS_SRC)(window);
  new Function('window', EXITED_SRC)(window);
  return window.DASH_TERM_EXITED;
}

function loadUi() {
  const window = {};
  new Function('window', PREFS_SRC)(window);
  new Function('window', HISTORY_SRC)(window);
  new Function('window', SRC)(window);
  return window.DASH_TERM_UI;
}

function loadHistory() {
  const window = { CT_TERM: { hasControlChar: (s) => /[\x00-\x1f\x7f]/.test(s) } };
  new Function('window', PREFS_SRC)(window);
  new Function('window', CHAT_TIME_SRC)(window);
  new Function('window', CHAT_RUN_SRC)(window);
  new Function('window', HISTORY_SRC)(window);
  new Function('window', SRC)(window);
  return window.DASH_TERM_HISTORY;
}

function loadChrome() {
  const window = {};
  new Function('window', PREFS_SRC)(window);
  new Function('window', SRC)(window);
  new Function('window', CHROME_SRC)(window);
  return window.DASH_TERM_CHROME;
}

function loadModals() {
  const window = {};
  new Function('window', SRC)(window);
  new Function('window', SETUP_SRC)(window);
  new Function('window', MODALS_SRC)(window);
  return window.DASH_TERM_MODALS;
}

test('rail moves keep rows inside a project and move its sessions together', () => {
  const { moveInRail } = loadState();
  const state = { sessions: [{ id: 'a', repo: 'one' }, { id: 'b', repo: 'two' }, { id: 'c', repo: 'one' }] };
  assert.equal(moveInRail(state, 'one', 'a', 2), undefined);
  state.railSave = moveInRail(state, 'one', 'a', 1);
  assert.deepEqual(state.railSave, ['c', 'a', 'b']);
  assert.deepEqual(moveInRail(state, 'two', null, 0), ['b', 'c', 'a']);
});

function loadState() {
  const window = { DASH_TERM_CHROME: loadChrome() };
  new Function('window', STATE_SRC)(window);
  return window.DASH_TERM_STATE;
}

function loadWs() {
  const window = {};
  new Function('window', STATE_SRC)(window);
  new Function('window', SRC)(window);
  new Function('window', WS_SRC)(window);
  return window.DASH_TERM_WS;
}

function loadPaste() {
  const window = {};
  new Function('window', PASTE_SRC)(window);
  return window.DASH_TERM_PASTE;
}

// Bug it catches (#3709, #3894): Send key mapped a chord to wrong control bytes, dropped literal Ctrl+V, or accepted prototype properties.
test('controlBytesForKey maps the 9 Send key chords and rejects unknown or prototype keys', () => {
  const ui = loadUi();
  assert.deepEqual(ui.SEND_KEYS.map((k) => k.label), [
    'Ctrl+W', 'Ctrl+T', 'Ctrl+N', 'Ctrl+C', 'Ctrl+D', 'Ctrl+L', 'Ctrl+V', 'Ctrl+Z', 'Esc',
  ]);
  assert.equal(ui.controlBytesForKey('Ctrl+W'), '\x17');
  assert.equal(ui.controlBytesForKey('Ctrl+T'), '\x14');
  assert.equal(ui.controlBytesForKey('Ctrl+N'), '\x0e');
  assert.equal(ui.controlBytesForKey('Ctrl+C'), '\x03');
  assert.equal(ui.controlBytesForKey('Ctrl+D'), '\x04');
  assert.equal(ui.controlBytesForKey('Ctrl+L'), '\x0c');
  assert.equal(ui.controlBytesForKey('Ctrl+V'), '\x16');
  assert.equal(ui.controlBytesForKey('Ctrl+Z'), '\x1a');
  assert.equal(ui.controlBytesForKey('Esc'), '\x1b');
  assert.equal(ui.controlBytesForKey('Ctrl+Q'), null);
  assert.equal(ui.controlBytesForKey('toString'), null);
  assert.equal(ui.controlBytesForKey('__proto__'), null);
});

// Bug it catches (#3732): CR/CRLF/LF pastes slipped past multiline detection or altered raw text.
test('splitPasteLines detects CR/LF/CRLF breaks and preserves raw paste text', () => {
  const ui = loadUi();
  assert.deepEqual(ui.splitPasteLines(''), { text: '', isMultiline: false });
  assert.deepEqual(ui.splitPasteLines('ls -la'), { text: 'ls -la', isMultiline: false });
  assert.deepEqual(ui.splitPasteLines('a\r\nb\r\nc'), { text: 'a\r\nb\r\nc', isMultiline: true });
  assert.deepEqual(ui.splitPasteLines('a\rb'), { text: 'a\rb', isMultiline: true });
  assert.deepEqual(ui.splitPasteLines('echo hi\n'), { text: 'echo hi\n', isMultiline: true });
  assert.equal(ui.endHeading('Foreman · api'), 'End Foreman · api?');
});

// Bug it catches (#3709): History filter threw on regex metacharacters, dropped case, or broke empty inputs.
test('filterHistoryLines handles empty input, case-insensitive substrings, multiple matches, and metacharacters', () => {
  const ui = loadUi();
  assert.deepEqual(ui.filterHistoryLines([], 'foo'), []);
  assert.deepEqual(ui.filterHistoryLines(null, 'foo'), []);
  assert.deepEqual(ui.filterHistoryLines(['one', 'two'], '   '), [
    { text: 'one', parts: [{ text: 'one', match: false }] },
    { text: 'two', parts: [{ text: 'two', match: false }] },
  ]);
  assert.deepEqual(ui.filterHistoryLines(['Foo foo bar', 'baz'], 'FOO'), [
    {
      text: 'Foo foo bar',
      parts: [
        { text: 'Foo', match: true },
        { text: ' ', match: false },
        { text: 'foo', match: true },
        { text: ' bar', match: false },
      ],
    },
  ]);
  assert.deepEqual(ui.filterHistoryLines(['check (a+b).* here', 'plain'], '(a+b).*'), [
    {
      text: 'check (a+b).* here',
      parts: [
        { text: 'check ', match: false },
        { text: '(a+b).*', match: true },
        { text: ' here', match: false },
      ],
    },
  ]);
});

// Bug it catches (#3709): Disconnected banner state showed Reconnect while locked or wrong title.
test('bannerKindForStatus and formatHistoryTitle match lock state and line limits', () => {
  const ui = loadUi();
  assert.deepEqual(ui.bannerKindForStatus('disconnected', true), {
    kind: 'disconnected',
    showReconnect: true,
    showUnlock: false,
  });
  assert.deepEqual(ui.bannerKindForStatus('disconnected', false), {
    kind: 'disconnected',
    showReconnect: false,
    showUnlock: true,
  });
  assert.equal(ui.bannerKindForStatus('connected', true), null);
  assert.deepEqual(ui.bannerKindForStatus('error', true, null, 'ticket boom'), {
    kind: 'error',
    showReconnect: true,
    showUnlock: false,
    message: 'ticket boom',
  });
  assert.deepEqual(ui.bannerKindForStatus('error', false, null, ''), {
    kind: 'error',
    showReconnect: false,
    showUnlock: true,
    message: 'Terminal connection error.',
  });
  assert.deepEqual(ui.bannerKindForStatus('exited', true, 1), { kind: 'exited', exitStatus: 1 });
  assert.deepEqual(ui.bannerKindForStatus('exited', true, 0), { kind: 'exited', exitStatus: 0 });
  assert.deepEqual(ui.bannerKindForStatus('exited', true, null), { kind: 'exited', exitStatus: null });
  assert.deepEqual(ui.bannerKindForStatus('ended', true), { kind: 'ended' });
  assert.equal(ui.exitedBannerText(1), 'Session exited (exit 1).');
  assert.equal(ui.exitedBannerText(0), 'Session exited (exit 0).');
  assert.equal(ui.exitedBannerText(null), 'Session exited.');
  assert.equal(ui.formatHistoryTitle(2000), 'History · Last 2,000 lines');
  assert.equal(ui.formatHistoryTitle(10000), 'History · Last 10,000 lines');
});

// Bug it catches (#3714): touch keys mapped to wrong ANSI bytes, Ctrl mapping accepted non-ASCII or prototype keys,
// or split/phone viewport thresholds drifted from 1100px / 700px.
test('touch key maps, ctrlByteForChar, viewport thresholds, and pickSplitPair enforce layout and ANSI contracts', () => {
  const ui = loadUi();
  assert.equal(ui.SPLIT_MIN_WIDTH, 1100);
  assert.equal(ui.PHONE_MAX_WIDTH, 700);
  assert.equal(ui.RAIL_SHEET_MAX_WIDTH, 820);
  assert.equal(ui.isSplitViewport(1100), true);
  assert.equal(ui.isSplitViewport(1099), false);
  assert.equal(ui.isPhoneViewport(700), true);
  assert.equal(ui.isPhoneViewport(701), false);
  assert.equal(ui.isRailSheetViewport(820), true);
  assert.equal(ui.isRailSheetViewport(821), false);
  assert.equal(ui.touchBytesForKey('Esc'), '\x1b');
  assert.equal(ui.touchBytesForKey('Tab'), '\t');
  assert.equal(ui.touchBytesForKey('CtrlC'), '\x03');
  assert.equal(ui.touchBytesForKey('Backspace'), '\x7f');
  assert.equal(ui.touchBytesForKey('ShiftTab'), '\x1b[Z');
  assert.equal(ui.touchBytesForKey('CtrlD'), '\x04');
  assert.equal(ui.touchBytesForKey('Up'), '\x1b[A');
  assert.equal(ui.touchBytesForKey('Down'), '\x1b[B');
  assert.equal(ui.touchBytesForKey('Left'), '\x1b[D');
  assert.equal(ui.touchBytesForKey('Right'), '\x1b[C');
  // Bug it catches (#3837): Enter touch key must map to '\r'.
  assert.equal(ui.touchBytesForKey('Enter'), '\r');
  assert.equal(ui.touchBytesForKey('Ctrl'), null);
  assert.equal(ui.touchBytesForKey('More'), null);
  assert.equal(ui.touchBytesForKey('toString'), null);
  assert.equal(ui.ctrlByteForChar('c'), '\x03');
  assert.equal(ui.ctrlByteForChar('C'), '\x03');
  assert.equal(ui.ctrlByteForChar('['), '\x1b');
  assert.equal(ui.ctrlByteForChar('?'), '\x7f');
  assert.equal(ui.ctrlByteForChar('1'), null);
  assert.equal(ui.ctrlByteForChar('cd'), null);
  assert.equal(ui.pickSplitPair([{ id: 'a' }], 'a'), null);
  assert.deepEqual(ui.pickSplitPair([{ id: 'a' }, { id: 'b' }, { id: 'c' }], 'b'), ['b', 'a']);
  assert.deepEqual(ui.pickSplitPair([{ id: 'a' }, { id: 'b' }, { id: 'c' }], 'missing'), ['a', 'b']);
});

test('session names drop only the final CLI repeated in the subtitle', () => {
  const { sessionNameWithSubtitle: name } = loadUi();
  assert.equal(name({ label: 'app research lane (antigravity)', cli: 'antigravity' }), 'app research lane');
  assert.equal(name({ label: 'app fast lane (codex)', cli: 'codex' }), 'app fast lane');
  assert.equal(name({ label: 'app (buildbox shell)', cli: 'shell-host' }), 'app (buildbox shell)');
  assert.equal(name({ label: 'app (claude)', cli: 'codex' }), 'app (claude)');
  assert.equal(name({ label: 'app (claude)' }), 'app (claude)');
  assert.equal(name({ label: 'app (claude) notes', cli: 'claude' }), 'app (claude) notes');
});

// Bug it catches (#3714 F3): Split pane headers displayed raw session.kind ids instead of mapped CLI labels,
// or leaked Object.prototype properties on unexpected cli/kind values.
test('sessionCliLabel maps known cli and kind values to display labels and guards prototype keys', () => {
  const ui = loadUi();
  assert.equal(ui.sessionCliLabel({ id: 's-1', kind: 'foreman', cli: 'claude' }), 'Claude Code');
  assert.equal(ui.sessionCliLabel({ id: 's-2', kind: 'foreman', cli: 'codex' }), 'Codex');
  assert.equal(ui.sessionCliLabel({ id: 's-3', kind: 'foreman', cli: 'opencode' }), 'OpenCode');
  assert.equal(ui.sessionCliLabel({ id: 's-4', kind: 'foreman', cli: 'antigravity' }), 'Antigravity');
  assert.equal(ui.sessionCliLabel({ id: 's-5', kind: 'shell-local' }), 'Login shell');
  assert.equal(ui.sessionCliLabel({ id: 's-6', kind: 'foreman' }), 'foreman');
  assert.equal(ui.sessionCliLabel({ id: 's-7', kind: 'foreman', cli: 'custom-cli' }), 'custom-cli');
  assert.equal(ui.sessionCliLabel({ id: 's-8', kind: 'foreman', cli: 'toString' }), 'toString');
  assert.equal(ui.sessionCliLabel({ id: 's-9', kind: 'foreman', cli: '__proto__' }), '__proto__');
  assert.equal(ui.sessionCliLabel(null), 'Login shell');
});

// Bug it catches (#3744 slice 1): Ghostty mounted with hardcoded #1e1e1e background and fixed 15px font
// on narrow mobile viewports instead of deriving theme from CSS --term-bg/--term-text and scaling fontSize.
test('termFontSizeForWidth, buildTermTheme, and readTermTheme derive responsive fontSize and active Board theme tokens', () => {
  const ui = loadUi();
  assert.equal(ui.DESKTOP_FONT_SIZE, 15);
  assert.equal(ui.MOBILE_FONT_SIZE, 12);
  assert.equal(ui.termFontSizeForWidth(1280), 15);
  assert.equal(ui.termFontSizeForWidth(701), 15);
  assert.equal(ui.termFontSizeForWidth(700), 12);
  assert.equal(ui.termFontSizeForWidth(390), 12);
  const darkTheme = ui.buildTermTheme('#0b0e14', '#e6ebf4');
  assert.equal(darkTheme.background, '#0b0e14');
  assert.equal(darkTheme.foreground, '#e6ebf4');
  assert.equal(darkTheme.cursor, '#e6ebf4');
  assert.equal(darkTheme.cursorAccent, '#0b0e14');
  assert.equal(darkTheme.selectionBackground, '#e6ebf4');
  assert.equal(darkTheme.selectionForeground, '#0b0e14');
  assert.equal(darkTheme.yellow, '#f3c46c');
  assert.equal(darkTheme.cyan, '#72d5e8');
  assert.equal(darkTheme.green, '#74dfa3');
  const lightTheme = ui.buildTermTheme(' #e6e9ef ', ' #2b3040 ');
  assert.equal(lightTheme.background, '#e6e9ef');
  assert.equal(lightTheme.foreground, '#2b3040');
  assert.equal(lightTheme.cursor, '#2b3040');
  assert.equal(lightTheme.cursorAccent, '#e6e9ef');
  assert.equal(lightTheme.selectionBackground, '#2b3040');
  assert.equal(lightTheme.selectionForeground, '#e6e9ef');
  assert.equal(lightTheme.yellow, '#8a5a00');
  assert.equal(lightTheme.cyan, '#0e7490');
  assert.equal(lightTheme.green, '#067647');
  assert.equal(ui.buildTermTheme('', '#e6ebf4'), null);
  assert.equal(ui.buildTermTheme('#0b0e14', '   '), null);
  const fakeDoc = { documentElement: { tag: 'html' } };
  const fakeWin = {
    getComputedStyle(el) {
      assert.equal(el, fakeDoc.documentElement);
      return {
        getPropertyValue(name) {
          if (name === '--term-bg') return ' #0b0e14 ';
          if (name === '--term-text') return ' #e6ebf4 ';
          return '';
        },
      };
    },
  };
  assert.deepEqual(ui.readTermTheme(fakeDoc, fakeWin), darkTheme);
  assert.equal(ui.readTermTheme(fakeDoc, { getComputedStyle: () => ({ getPropertyValue: () => '' }) }), null);

  // readTermFontFamily prefers computed .gcanvas fontFamily, ignores unresolved var(), and falls back to --mono.
  const canvasEl = { tag: 'div' };
  const fontWin = {
    getComputedStyle(el) {
      if (el === canvasEl) return { fontFamily: ' Menlo, monospace ', getPropertyValue: () => '' };
      if (el === fakeDoc.documentElement) return { fontFamily: '', getPropertyValue: (n) => (n === '--mono' ? ' ui-monospace, monospace ' : '') };
      return { fontFamily: '', getPropertyValue: () => '' };
    },
  };
  assert.equal(ui.readTermFontFamily(fakeDoc, fontWin, canvasEl), 'Menlo, monospace');
  assert.equal(ui.readTermFontFamily(fakeDoc, fontWin, null), 'ui-monospace, monospace');
  const varWin = {
    getComputedStyle(el) {
      if (el === canvasEl) return { fontFamily: 'var(--mono)', getPropertyValue: () => '' };
      return { fontFamily: '', getPropertyValue: (n) => (n === '--mono' ? 'Consolas, monospace' : '') };
    },
  };
  assert.equal(ui.readTermFontFamily(fakeDoc, varWin, canvasEl), 'Consolas, monospace');
  assert.equal(ui.readTermFontFamily(fakeDoc, { getComputedStyle: () => ({ fontFamily: '', getPropertyValue: () => '' }) }, canvasEl), null);
});

// Bug it catches: reconnect delays grow past 8 seconds during a long outage.
test('reconnectDelayMs doubles the wait up to 8 seconds', () => {
  const ui = loadUi();
  assert.equal(ui.RECONNECT_BASE_MS, 1000);
  assert.equal(ui.RECONNECT_MAX_MS, 8000);
  assert.deepEqual([1, 2, 3, 4, 5, 6].map((n) => ui.reconnectDelayMs(n)), [1000, 2000, 4000, 8000, 8000, 8000]);
  assert.equal(ui.reconnectDelayMs(0), 1000);
  assert.equal(ui.reconnectDelayMs(NaN), 1000);
});

// Bug it catches (#3765 slice 2): choiceSummaryFor returned stale/wrong labels for missing repo,
// unconfigured/invalid researchClis, missing cli, fast lane, shells, or external/managed foremen.
test('choiceSummaryFor returns labels and descriptions for every New terminal selection state', () => {
  const modals = loadModals();
  const base = { newKind: null, researchClis: {}, foremen: [] };
  assert.deepEqual(modals.choiceSummaryFor(base, '', 'claude'), {
    title: 'No project available',
    desc: 'Add a local checkout to start a terminal.',
  });
  assert.deepEqual(modals.choiceSummaryFor(base, 'api', ''), {
    title: 'CLI required',
    desc: 'Select a CLI to start a terminal.',
  });
  assert.deepEqual(modals.choiceSummaryFor(base, 'api', 'shell-local'), {
    title: 'Shell · This machine',
    desc: 'Interactive login shell in api.',
  });
  assert.deepEqual(modals.choiceSummaryFor(base, 'api', 'shell-host'), {
    title: 'Shell · Build host (SSH)',
    desc: 'Isolated SSH shell on the remote build host conveyor-term service.',
  });
  assert.deepEqual(modals.choiceSummaryFor(base, 'api', 'claude'), {
    title: 'Foreman · Claude Code',
    desc: 'Foreman with Claude Code in api.',
  });
  assert.deepEqual(modals.choiceSummaryFor({ ...base, foremen: [{ repo: 'api', external: true }] }, 'api', 'claude'), {
    title: 'Foreman · Claude Code',
    desc: 'Foreman with Claude Code in api.',
  });
  assert.deepEqual(modals.choiceSummaryFor({ ...base, newKind: 'lane-fast' }, 'api', 'codex'), {
    title: 'Fast lane · Codex',
    desc: 'Fast lane with Codex in the verified Fast lane worktree for api.',
  });
  for (const researchClis of [{}, { api: 'bogus' }, { api: 'shell-local' }, { api: 'shell-host' }, { api: '' }]) {
    assert.deepEqual(modals.choiceSummaryFor({ ...base, newKind: 'lane-research', researchClis }, 'api', 'claude'), {
      title: 'Research lane · Not configured',
      desc: 'Set lanes.research in .conveyor/project.json for api.',
    });
  }
  // Research lane displays the selected CLI, falling back to lanes.research.cli when cli is empty.
  assert.deepEqual(modals.choiceSummaryFor({ ...base, newKind: 'lane-research', researchClis: { api: 'codex' } }, 'api', 'claude'), {
    title: 'Research lane · Claude Code',
    desc: 'Research lane with Claude Code in the guarded Research lane worktree for api.',
  });
  assert.deepEqual(modals.choiceSummaryFor({ ...base, newKind: 'lane-research', researchClis: { api: 'codex' } }, 'api', ''), {
    title: 'Research lane · Codex',
    desc: 'Research lane with Codex in the guarded Research lane worktree for api.',
  });
});

// Bug it catches (#3765 slice 2): policyMfaBlockReason failed to block local device access or mfa:false
// accounts from saving admin-mfa, or blocked valid named admins with MFA enabled.
test('policyMfaBlockReason blocks local and mfa:false admins and allows eligible named admins', () => {
  const modals = loadModals();
  assert.equal(
    modals.policyMfaBlockReason({ me: { role: 'admin', local: true, mfa: true } }),
    'Remote mode requires a named admin login session, not local device access.',
  );
  assert.equal(
    modals.policyMfaBlockReason({ me: { role: 'admin', mfa: false } }),
    'Enable authenticator MFA on your admin account before saving remote mode.',
  );
  assert.equal(modals.policyMfaBlockReason({ me: { role: 'admin', mfa: true } }), '');
  assert.equal(modals.policyMfaBlockReason({ me: { role: 'admin' } }), '');
  assert.equal(modals.policyMfaBlockReason({ me: null }), '');
});

// Bug it catches (#3765 slice 2, E1): changing mode while an admin-mfa save POST is in flight
// let syncPolicyFields re-enable policySubmit and send a racing second POST /api/terms/policy.
test('syncPolicyFields keeps policySubmit disabled and blocks second submit while a policy save is in flight', async () => {
  const modals = loadModals();
  const els = {
    modalPolicy: {},
    policyMode: { value: 'admin-mfa' },
    policyModeNote: { textContent: '' },
    policyOriginRow: { hidden: false },
    policyOrigin: { value: 'https://board.example.com:8443' },
    policyCodeRow: { hidden: false },
    policyCode: { value: '123456' },
    policyOwnerRow: { hidden: true },
    policyOwner: { value: '' },
    policyMfaWarn: { hidden: true, textContent: '' },
    policyError: { hidden: true, textContent: '' },
    policySubmit: { disabled: false },
  };
  const state = {
    me: { user: 'max', role: 'admin', mfa: true },
    policySaving: false,
    policyAdmins: [],
    policyAdminsError: '',
  };
  const posted = [];
  let resolvePost = null;
  let rejectPost = null;
  let modalOpen = true;
  const actions = {
    setText: (el, text) => { el.textContent = text; },
    setErr: (el, text) => { el.textContent = text || ''; el.hidden = !text; },
    focusQuiet: () => {},
    resetUnlockedState: () => {},
    loadTerms: async () => {},
    setModalState: (_el, open) => { modalOpen = open; },
    postJson: (url, payload) => {
      posted.push({ url, payload });
      return new Promise((resolve, reject) => { resolvePost = resolve; rejectPost = reject; });
    },
  };
  const ctrl = modals.createTermModals({ els, state, actions });
  const ev = { preventDefault() {} };

  const first = ctrl.handlePolicySubmit(ev);
  assert.equal(state.policySaving, true);
  assert.equal(els.policySubmit.disabled, true);
  assert.equal(posted.length, 1);

  els.policyMode.value = 'local';
  ctrl.syncPolicyFields();
  assert.equal(els.policySubmit.disabled, true);
  await ctrl.handlePolicySubmit(ev);
  assert.equal(posted.length, 1);

  resolvePost({ mode: 'admin-mfa' });
  await first;
  assert.equal(state.policySaving, false);
  assert.equal(modalOpen, false);
  assert.equal(els.policySubmit.disabled, false);

  // If the save fails after switching to a blocked mode, Save stays disabled.
  els.policyMode.value = 'local';
  els.policyCode.value = '654321';
  const second = ctrl.handlePolicySubmit(ev);
  assert.equal(state.policySaving, true);
  assert.equal(els.policySubmit.disabled, true);
  assert.equal(posted.length, 2);
  state.me = { user: 'local', role: 'admin', local: true };
  els.policyMode.value = 'admin-mfa';
  ctrl.syncPolicyFields();
  assert.equal(els.policySubmit.disabled, true);
  rejectPost(new Error('save failed'));
  await second;
  assert.equal(state.policySaving, false);
  assert.equal(els.policySubmit.disabled, true);
  assert.equal(els.policyError.textContent, 'save failed');
});

// Bug it catches (#4504): Start fresh only handled Foremen or sent forbidden fields (cli/mode on shells,
// mode=yolo on non-Claude Foremen, or mode on shell-local Fast lanes).
test('canStartFresh and buildStartFreshPayload cover foreman, lanes, local shells, and remote shells', () => {
  const exited = loadExited();
  const unlocked = { unlocked: true };
  for (const cli of ['claude', 'codex', 'opencode', 'antigravity']) {
    assert.equal(exited.canStartFresh(unlocked, { kind: 'foreman', repo: 'api', cli }), true);
    assert.deepEqual(
      exited.buildStartFreshPayload({ kind: 'foreman', repo: 'api', cli, mode: 'auto' }),
      { kind: 'foreman', repo: 'api', cli, new: true, mode: 'auto' },
    );
  }
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'foreman', repo: 'api', cli: 'claude', mode: 'yolo' }),
    { kind: 'foreman', repo: 'api', cli: 'claude', new: true, mode: 'yolo' },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'foreman', repo: 'api', cli: 'codex', mode: 'yolo' }),
    { kind: 'foreman', repo: 'api', cli: 'codex', new: true },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo' }),
    { kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo' },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'lane-fast', repo: 'api', cli: 'shell-local', mode: 'yolo' }),
    { kind: 'lane-fast', repo: 'api', cli: 'shell-local' },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'lane-research', repo: 'api', cli: 'claude', mode: 'auto' }),
    { kind: 'lane-research', repo: 'api', cli: 'claude', mode: 'auto' },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'shell-local', repo: 'api', cli: 'bash', mode: 'yolo' }),
    { kind: 'shell-local', repo: 'api' },
  );
  assert.deepEqual(
    exited.buildStartFreshPayload({ kind: 'shell-host', repo: 'api', cli: 'ssh', mode: 'yolo' }),
    { kind: 'shell-host', repo: 'api' },
  );
  assert.equal(exited.canStartFresh({ unlocked: false }, { kind: 'foreman', repo: 'api', cli: 'codex' }), false);
  assert.equal(exited.canStartFresh(unlocked, { kind: 'shell-local', repo: '' }), false);
  assert.equal(exited.canStartFresh(unlocked, { kind: 'foreman', repo: 'api', cli: 'shell-local' }), false);
  assert.equal(exited.canStartFresh(unlocked, { kind: 'lane-research', repo: 'api', cli: 'shell-local' }), false);
  assert.equal(exited.canStartFresh(unlocked, { kind: 'external', repo: 'api', cli: 'claude' }), false);
  assert.equal(exited.canStartFresh(unlocked, null), false);
});

// Bug it catches (#4504): Clear exited label/heading/exit status/skipped notice formatting regressed.
test('terminal-exited pure helpers filter dead sessions and format Clear exited copy and prune notices', () => {
  const exited = loadExited();
  const list = [
    { id: 's1', dead: true, exitStatus: 0 },
    { id: 's2', dead: false, exitStatus: null },
    { id: 's3', dead: true, exitStatus: null },
  ];
  assert.deepEqual(exited.deadSessions(list).map((s) => s.id), ['s1', 's3']);
  assert.equal(exited.clearExitedLabel(2), 'Clear exited (2)');
  assert.equal(exited.clearExitedHeading(1), 'Remove 1 exited session?');
  assert.equal(exited.clearExitedHeading(2), 'Remove 2 exited sessions?');
  assert.equal(exited.clearExitedExitText(list[0]), 'exit 0');
  assert.equal(exited.clearExitedExitText(list[2]), 'exited');
  assert.equal(exited.formatPruneNotice({ killed: ['s1'], skipped: [] }), '');
  assert.equal(
    exited.formatPruneNotice({ killed: ['s1'], skipped: [{ sessionId: 's3', reason: 'live' }] }),
    'Cleared 1 exited session; kept 1 (live).',
  );
  assert.equal(
    exited.formatPruneNotice({ killed: [], skipped: [{ sessionId: 's1', reason: 'mixed' }, { sessionId: 's3', reason: 'live' }] }),
    'No exited sessions removed; kept 2 (mixed, live).',
  );
});

// Bug it catches (#3780 slice 2): remote-only repos left shell-local enabled/selected and offered
// shell-host for repos that only had a local target.
test('shellTargetPolicy scopes shell-local and shell-host availability to the selected repo', () => {
  const modals = loadModals();
  const targets = [
    null,
    { kind: 'shell-host', repo: 'remote', label: 'remote (buildbox shell)' },
    { kind: 'shell-local', repo: 'both', label: 'both shell' },
    { kind: 'shell-host', repo: 'both', label: 'both (buildbox shell)' },
    { kind: 'shell-local', repo: 'local', label: 'local shell' },
  ];
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: null }, 'remote'), {
    hasLocal: false, hasHost: true, allowHost: true, allowLocal: false, remoteOnly: true,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: null }, 'both'), {
    hasLocal: true, hasHost: true, allowHost: true, allowLocal: true, remoteOnly: false,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: null }, 'local'), {
    hasLocal: true, hasHost: false, allowHost: false, allowLocal: true, remoteOnly: false,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: null }, 'missing'), {
    hasLocal: false, hasHost: false, allowHost: false, allowLocal: true, remoteOnly: false,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: 'lane-fast' }, 'remote'), {
    hasLocal: false, hasHost: true, allowHost: false, allowLocal: true, remoteOnly: false,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets, newKind: 'lane-research' }, 'remote'), {
    hasLocal: false, hasHost: true, allowHost: false, allowLocal: true, remoteOnly: false,
  });
  assert.deepEqual(modals.shellTargetPolicy({ targets: [], newKind: null }, ''), {
    hasLocal: false, hasHost: false, allowHost: false, allowLocal: true, remoteOnly: false,
  });
});

// Bug it catches (#3780 slice 2): shell-host sessions showed hardcoded LOCAL / local instead of session.host
// in status bar, pane head, and rail header labels.
test('sessionScopeLabel, statusBarSessionLabel, and railSectionTag display session.host for shell-host sessions', () => {
  const chrome = loadChrome();
  const host = { id: 'host-ct-1', kind: 'shell-host', repo: 'api', host: 'buildbox', label: 'api (buildbox shell)' };
  const hostPadded = { id: 'host-ct-2', kind: 'shell-host', repo: 'api', host: '  build-02  ' };
  const hostMissing = { id: 'host-ct-3', kind: 'shell-host', repo: 'api' };
  const hostNoRepo = { id: 'host-ct-4', kind: 'shell-host', host: 'buildbox', label: 'buildbox shell' };
  const local = { id: 'ct-1', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const foreman = { id: 'ct-2', kind: 'foreman', repo: 'api', cli: 'claude' };

  assert.equal(chrome.sessionScopeLabel(host), 'buildbox');
  assert.equal(chrome.sessionScopeLabel(hostPadded), 'build-02');
  assert.equal(chrome.sessionScopeLabel(hostMissing), 'REMOTE');
  assert.equal(chrome.sessionScopeLabel(local), 'LOCAL');
  assert.equal(chrome.sessionScopeLabel(foreman), 'LOCAL');

  assert.equal(chrome.statusBarSessionLabel(host, { id: host.id }), 'buildbox · api');
  assert.equal(chrome.statusBarSessionLabel(hostMissing, { id: hostMissing.id }), 'REMOTE · api');
  assert.equal(chrome.statusBarSessionLabel(hostNoRepo, { id: hostNoRepo.id }), 'buildbox shell');
  assert.equal(chrome.statusBarSessionLabel(local, { id: local.id }), 'LOCAL · api');
  assert.equal(chrome.statusBarSessionLabel(null, { id: 'gone' }), 'gone');

  assert.equal(chrome.railSectionTag([host]), 'buildbox');
  assert.equal(chrome.railSectionTag([host, { ...host, id: 'host-ct-5' }]), 'buildbox');
  assert.equal(chrome.railSectionTag([local, host]), 'local, buildbox');
  assert.equal(chrome.railSectionTag([hostMissing]), 'remote');
  assert.equal(chrome.railSectionTag([local]), 'local');
  assert.equal(chrome.railSectionTag([]), 'local');
});

// Bug it catches (#3779 slice 1): hidden iframe viewports (0x0 or non-positive side) were treated as narrow mobile viewports.
test('isHiddenViewport flags non-positive viewport dimensions and ignores positive or missing values', () => {
  const ui = loadUi();
  assert.equal(ui.isHiddenViewport(0, 0), true);
  assert.equal(ui.isHiddenViewport(0, 800), true);
  assert.equal(ui.isHiddenViewport(1280, 0), true);
  assert.equal(ui.isHiddenViewport(-1, 800), true);
  assert.equal(ui.isHiddenViewport(1280, 800), false);
  assert.equal(ui.isHiddenViewport(390, 844), false);
  assert.equal(ui.isHiddenViewport(undefined, undefined), false);
  assert.equal(ui.isHiddenViewport(Number.NaN, 800), false);
});

// Bug it catches (#3830): touch/phone detection ignored (pointer: coarse) or left inputmode unset on touch viewports.
test('isCoarsePointer, isTouchViewport, and inputModeForViewport handle phone width, coarse pointer, and keyboard toggle', () => {
  const ui = loadUi();
  const fineWin = (w) => ({
    innerWidth: w,
    matchMedia: () => ({ matches: false }),
  });
  const coarseWin = (w) => ({
    innerWidth: w,
    matchMedia: (q) => ({ matches: q === '(pointer: coarse)' }),
  });
  assert.equal(ui.isCoarsePointer(null), false);
  assert.equal(ui.isCoarsePointer({ innerWidth: 1280 }), false);
  assert.equal(ui.isCoarsePointer(fineWin(1280)), false);
  assert.equal(ui.isCoarsePointer(coarseWin(1280)), true);

  assert.equal(ui.isTouchViewport(fineWin(1280)), false);
  assert.equal(ui.isTouchViewport(fineWin(701)), false);
  assert.equal(ui.isTouchViewport(fineWin(700)), true);
  assert.equal(ui.isTouchViewport(fineWin(390)), true);
  assert.equal(ui.isTouchViewport(coarseWin(1024)), true);

  assert.equal(ui.inputModeForViewport(false, false), '');
  assert.equal(ui.inputModeForViewport(false, true), '');
  assert.equal(ui.inputModeForViewport(true, false), 'none');
  assert.equal(ui.inputModeForViewport(true, true), 'text');
});

// Bug it catches (#3839): buildNewPayload dropped mode:'yolo' on YOLO-capable agent sessions or leaked mode on shells or non-Claude Foremen.
test('buildNewPayload sends mode yolo only for YOLO-capable agent sessions', () => {
  const modals = loadModals();
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'claude', 'yolo'), { kind: 'foreman', repo: 'api', cli: 'claude', mode: 'yolo' });
  assert.deepEqual(modals.buildNewPayload('lane-fast', 'api', 'codex', 'yolo'), { kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo' });
  assert.deepEqual(modals.buildNewPayload('lane-research', 'api', 'opencode', 'yolo'), { kind: 'lane-research', repo: 'api', cli: 'opencode', mode: 'yolo' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'claude', 'auto'), { kind: 'foreman', repo: 'api', cli: 'claude' });
  assert.deepEqual(modals.buildNewPayload('lane-fast', 'api', 'codex'), { kind: 'lane-fast', repo: 'api', cli: 'codex' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'codex', 'yolo'), { kind: 'foreman', repo: 'api', cli: 'codex' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'opencode', 'yolo'), { kind: 'foreman', repo: 'api', cli: 'opencode' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'antigravity', 'yolo'), { kind: 'foreman', repo: 'api', cli: 'antigravity' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'shell-local', 'yolo'), { kind: 'shell-local', repo: 'api' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'shell-host', 'yolo'), { kind: 'shell-host', repo: 'api' });
  // Bug it catches (#4551 slice 3): Session: Shell must emit the exact existing shell-local/shell-host payloads.
  assert.deepEqual(modals.buildNewPayload('shell', 'api', 'shell-local', 'yolo', 'm1', 'high'), { kind: 'shell-local', repo: 'api' });
  assert.deepEqual(modals.buildNewPayload('shell', 'api', 'shell-host', 'yolo', 'm1', 'high'), { kind: 'shell-host', repo: 'api' });
  assert.deepEqual(modals.buildNewPayload('lane-fast', 'api', 'shell-local', 'yolo'), { kind: 'lane-fast', repo: 'api', cli: 'shell-local' });
  // Bug it catches (#3853): buildNewPayload dropped model on agent sessions, sent empty model, or leaked model onto shells.
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'claude', 'auto', 'claude-sonnet-5-5'), {
    kind: 'foreman', repo: 'api', cli: 'claude', model: 'claude-sonnet-5-5',
  });
  assert.deepEqual(modals.buildNewPayload('lane-fast', 'api', 'codex', 'yolo', 'gpt-5-codex'), {
    kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo', model: 'gpt-5-codex',
  });
  assert.deepEqual(modals.buildNewPayload('lane-research', 'api', 'opencode', 'auto', 'opencode:p/m'), {
    kind: 'lane-research', repo: 'api', cli: 'opencode', model: 'opencode:p/m',
  });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'claude', 'auto', ''), { kind: 'foreman', repo: 'api', cli: 'claude' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'shell-local', 'auto', 'claude-sonnet-5-5'), { kind: 'shell-local', repo: 'api' });
  assert.deepEqual(modals.buildNewPayload(null, 'api', 'shell-host', 'auto', 'claude-sonnet-5-5'), { kind: 'shell-host', repo: 'api' });
  assert.deepEqual(modals.buildNewPayload('lane-fast', 'api', 'shell-local', 'auto', 'gpt-5-codex'), { kind: 'lane-fast', repo: 'api', cli: 'shell-local' });
});

// Bug it catches (#3848): openExitedSession left stale entry.programStatus in memory when a session exited.
test('openExitedSession clears entry.programStatus and closes any active socket', async () => {
  const wsMod = loadWs();
  let closed = false;
  let rendered = false;
  const entry = {
    id: 's-exit',
    status: 'connected',
    programStatus: { state: 'working', progress: 42, label: 'running' },
    ws: { close() { closed = true; } },
    adapter: null,
  };
  const ctx = {
    els: { bannerDisc: { hidden: true } },
    actions: {
      renderChrome() { rendered = true; },
      fitAndResize() {},
    },
  };
  await wsMod.openExitedSession(ctx, entry);
  assert.equal(closed, true);
  assert.equal(rendered, true);
  assert.equal(entry.status, 'exited');
  assert.equal(entry.programStatus, null);
});

// Bug it catches (#3894): pasteShortcutAction misclassified non-Mac Ctrl+V, macOS Ctrl+V, Ctrl+Shift+V, Cmd+V, or composing/non-V keys.
test('pasteShortcutAction classifies Ctrl+V, Ctrl+Shift+V, and Cmd+V per platform and ignores other keys', () => {
  const paste = loadPaste();
  const kd = (over) => ({
    type: 'keydown', key: 'v', ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, isComposing: false, ...over,
  });
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true }), false), 'native');
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, key: 'V' }), false), 'native');
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true }), true), 'clipboard');
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, shiftKey: true, key: 'V' }), false), 'clipboard');
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, shiftKey: true, key: 'v' }), true), 'clipboard');
  assert.equal(paste.pasteShortcutAction(kd({ metaKey: true }), true), null);
  assert.equal(paste.pasteShortcutAction(kd({ metaKey: true }), false), null);
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, altKey: true }), false), null);
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, isComposing: true }), false), null);
  assert.equal(paste.pasteShortcutAction(kd({ type: 'keyup', ctrlKey: true }), false), null);
  assert.equal(paste.pasteShortcutAction(kd({ ctrlKey: true, key: 'c' }), false), null);
  assert.equal(paste.pasteShortcutAction(null, false), null);
});

// Bug it catches: terminal status transitions reset different subsets of errorMessage, programStatus, and reconnectAttempts
// (for example, reconcileClosedSession and finishEndKill reset none), or reset reconnectAttempts on idle/connecting/error.
test('setEntryStatus applies STATUS_RESETS for every status, keeps reconnectAttempts on idle/connecting/error, and rejects unknown statuses', () => {
  const { STATUS_RESETS, setEntryStatus } = loadState();
  const makeDirty = () => ({
    status: 'connected',
    errorMessage: 'stale error',
    programStatus: { state: 'working', progress: 42, label: 'running' },
    reconnectAttempts: 3,
  });

  const expectedStatuses = ['idle', 'connecting', 'connected', 'disconnected', 'exited', 'ended', 'error'];
  assert.deepEqual(Object.keys(STATUS_RESETS).sort(), [...expectedStatuses].sort());

  for (const status of ['connected', 'disconnected', 'exited', 'ended']) {
    const entry = makeDirty();
    assert.equal(setEntryStatus(entry, status, 'ignored'), entry);
    assert.equal(entry.status, status);
    assert.equal(entry.errorMessage, '');
    assert.equal(entry.programStatus, null);
    assert.equal(entry.reconnectAttempts, 0);
  }

  for (const status of ['idle', 'connecting']) {
    const entry = makeDirty();
    assert.equal(setEntryStatus(entry, status, 'ignored'), entry);
    assert.equal(entry.status, status);
    assert.equal(entry.errorMessage, '');
    assert.equal(entry.programStatus, null);
    assert.equal(entry.reconnectAttempts, 3);
  }

  const errored = makeDirty();
  setEntryStatus(errored, 'error', 'ticket failed');
  assert.equal(errored.status, 'error');
  assert.equal(errored.errorMessage, 'ticket failed');
  assert.equal(errored.programStatus, null);
  assert.equal(errored.reconnectAttempts, 3);

  const erroredEmpty = makeDirty();
  setEntryStatus(erroredEmpty, 'error');
  assert.equal(erroredEmpty.errorMessage, '');
  assert.equal(erroredEmpty.programStatus, null);
  assert.equal(erroredEmpty.reconnectAttempts, 3);

  assert.equal(setEntryStatus(null, 'idle'), null);
  assert.throws(() => setEntryStatus(makeDirty(), 'bogus'), /Unknown terminal status/);
  assert.throws(() => setEntryStatus(makeDirty(), 'toString'), /Unknown terminal status/);
  assert.throws(() => setEntryStatus(makeDirty(), '__proto__'), /Unknown terminal status/);
});

test('phone labels distinguish lanes and remote shells, and arrows start at either end before a pick', () => {
  const { phoneSessionLabel, adjacentSession } = loadState();
  assert.equal(phoneSessionLabel({ kind: 'lane-fast', cli: 'codex' }), 'Fast lane · codex');
  assert.equal(phoneSessionLabel({ kind: 'lane-research', cli: 'claude' }), 'Research · claude');
  // Whitespace must not hide the remote tag or pad the host on the phone.
  assert.equal(phoneSessionLabel({ kind: 'shell-host', host: ' build ' }), 'Shell · build');
  assert.equal(phoneSessionLabel({ kind: 'shell-host', host: ' ' }), 'Shell · remote');
  assert.equal(phoneSessionLabel({ kind: 'shell-local' }), 'Shell · local');
  const sessions = [{ id: 'a' }, { id: 'b' }];
  assert.equal(adjacentSession({ sessions }, 1).id, 'a');
  assert.equal(adjacentSession({ sessions }, -1).id, 'b');
});

// Bug it catches: active tab switches skipped touch/History/notice cleanup (as removeSession did), cleared notices on null->tab,
// overwrote the saved session on lock/unload, or accepted unknown switch reasons.
test('switchActive runs hooks per transition reason, preserves saved session on lock/unload, and rejects unknown reasons', () => {
  const { switchActive } = loadState();
  const makeLog = () => {
    const events = [];
    return {
      events,
      hooks: {
        resetTouch: () => events.push('resetTouch'),
        closeHistory: (restore) => events.push(`closeHistory:${restore}`),
        clearNotice: () => events.push('clearNotice'),
        saveLastSession: (id) => events.push(`save:${id}`),
      },
    };
  };

  // Same active tab is a no-op.
  const same = makeLog();
  const stSame = { activeId: 's-1' };
  assert.equal(switchActive(stSame, 's-1', 'activate', same.hooks), false);
  assert.deepEqual(same.events, []);

  // null -> tab saves last session and returns true without clearing initial notice/touch/history.
  const initial = makeLog();
  const stInit = { activeId: null };
  assert.equal(switchActive(stInit, 's-1', 'activate', initial.hooks), true);
  assert.equal(stInit.activeId, 's-1');
  assert.deepEqual(initial.events, ['save:s-1']);

  // tab -> other tab resets touch, closes history, clears notice, saves new tab, and returns true.
  const swap = makeLog();
  const stSwap = { activeId: 's-1' };
  assert.equal(switchActive(stSwap, 's-2', 'remove', swap.hooks), true);
  assert.equal(stSwap.activeId, 's-2');
  assert.deepEqual(swap.events, ['resetTouch', 'closeHistory:false', 'clearNotice', 'save:s-2']);

  // tab -> null (prune/remove last tab) runs cleanup, does not save, and returns false.
  const clear = makeLog();
  const stClear = { activeId: 's-1' };
  assert.equal(switchActive(stClear, null, 'prune', clear.hooks), false);
  assert.equal(stClear.activeId, null);
  assert.deepEqual(clear.events, ['resetTouch', 'closeHistory:false', 'clearNotice']);

  // lock/unload resets touch and closes history without clearing notice or saving last session.
  for (const reason of ['lock', 'unload']) {
    const q = makeLog();
    const st = { activeId: 's-1' };
    assert.equal(switchActive(st, null, reason, q.hooks), false);
    assert.equal(st.activeId, null);
    assert.deepEqual(q.events, ['resetTouch', 'closeHistory:false']);
  }

  // Unknown reason throws without mutating state.
  const stBad = { activeId: 's-1' };
  assert.throws(() => switchActive(stBad, 's-2', 'bogus'), /Unknown active tab switch reason/);
  assert.equal(stBad.activeId, 's-1');
});

// Bug it catches: a failed read with an earlier list gave Research lane no CLI default, or a good list or a Board on the
// build host gave it one.
test('Research lane has CLI default only where the Board could not read the models of the CLI', () => {
  const window = {};
  new Function('window', SETUP_SRC)(window);
  const { offersDefault } = window.DASH_TERM_RESEARCH_SETUP;
  const remote = { remoteBuildHost: true, modelFaults: { codex: 'timed out' } };
  assert.equal(offersDefault(remote, 'codex', true, true), true);
  assert.equal(offersDefault(remote, 'claude', true, false), true);
  assert.equal(offersDefault(remote, 'claude', true, true), false);
  assert.equal(offersDefault({ modelFaults: {} }, 'claude', true, false), false);
  assert.equal(offersDefault({}, 'claude', false, true), true);
});

// Bug it catches (#4011 slice 2): pure Research lane setup helpers misclassified eligible, registered,
// no-checkout, invalid-pack, invalid-host, or already-configured projects or dropped effort from setup payload.
test('Research lane setup helpers handle default, registered, exception, and configured states', () => {
  const modals = loadModals();
  const base = {
    newKind: 'lane-research',
    researchClis: {},
    researchSetup: {
      fresh: { status: 'setup', folder: '/srv/fresh-research', registered: false, defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium' },
      reg: { status: 'setup', folder: '/srv/custom-wt', registered: true, defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium' },
      remote: { status: 'no-checkout', error: 'remote has no main checkout on this machine.' },
      badp: { status: 'invalid-pack', error: 'lanes.research in .conveyor/project.json for badp is invalid.' },
      badh: { status: 'invalid-host', error: 'lanes.research in conveyor/host.json for badh is invalid.' },
    },
  };
  assert.equal(modals.isResearchSetupEligible(base, 'fresh'), true);
  assert.equal(modals.isResearchSetupEligible(base, 'reg'), true);
  assert.equal(modals.isResearchSetupEligible(base, 'remote'), false);
  assert.equal(modals.isResearchSetupEligible(base, 'badp'), false);
  assert.equal(modals.isResearchSetupEligible(base, 'badh'), false);
  assert.equal(modals.isResearchSetupEligible({ ...base, researchClis: { fresh: 'codex' } }, 'fresh'), false);

  assert.deepEqual(modals.choiceSummaryFor(base, 'fresh', 'claude'), {
    title: 'Set up Research lane',
    desc: 'Creates /srv/fresh-research and saves your choice on this machine. Commits nothing to fresh.',
  });
  assert.deepEqual(modals.choiceSummaryFor(base, 'reg', 'claude'), {
    title: 'Set up Research lane',
    desc: 'Uses /srv/custom-wt and saves your choice on this machine. Commits nothing to reg.',
  });
  assert.equal(modals.choiceSummaryFor(base, 'remote', 'claude').title, 'Research lane · No local checkout');
  assert.equal(modals.choiceSummaryFor(base, 'badp', 'claude').title, 'Research lane · Invalid setting');
  assert.match(modals.choiceSummaryFor(base, 'badp', 'claude').desc, /\.conveyor\/project\.json/);
  assert.equal(modals.choiceSummaryFor(base, 'badh', 'claude').title, 'Research lane · Invalid setting');
  assert.match(modals.choiceSummaryFor(base, 'badh', 'claude').desc, /conveyor\/host\.json/);

  assert.deepEqual(modals.buildResearchSetupPayload('fresh', 'claude', 'claude-fable-5-2', 'medium'), {
    repo: 'fresh', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium',
  });
  assert.deepEqual(modals.buildResearchSetupPayload('fresh', 'antigravity', 'gemini-4-neon-high', ''), {
    repo: 'fresh', cli: 'antigravity', model: 'gemini-4-neon-high',
  });
  // Bug it catches (#4011 slice 3): newFolder flag omitted or dirty-branch summary dropped branch/pluralized file count.
  assert.deepEqual(modals.buildResearchSetupPayload('fresh', 'claude', 'claude-fable-5-2', 'medium', true), {
    repo: 'fresh', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium', newFolder: true,
  });
  assert.equal(modals.researchDirtySummary(null), null);
  assert.deepEqual(modals.researchDirtySummary({ folder: '/srv/old-wt', branch: 'wip', changedFiles: 1 }), {
    title: 'Registered folder has changes',
    desc: '/srv/old-wt is on branch wip with 1 changed file. Choose Use a new folder to leave it untouched and register a new folder, or Cancel.',
  });
  assert.deepEqual(modals.researchDirtySummary({ folder: '/srv/old-wt', branch: 'feature/x', changedFiles: 3 }), {
    title: 'Registered folder has changes',
    desc: '/srv/old-wt is on branch feature/x with 3 changed files. Choose Use a new folder to leave it untouched and register a new folder, or Cancel.',
  });
  // Bug it catches (E2, #4011 slice 3): dirty summary/note contradicted the Use a new folder / Try again button text.
  assert.deepEqual(modals.researchDirtySummary({ folder: '/srv/old-wt', branch: 'feature/x', changedFiles: 3 }, true), {
    title: 'Registered folder has changes',
    desc: '/srv/old-wt is on branch feature/x with 3 changed files. Choose Try again to leave it untouched and register a new folder, or Cancel.',
  });
  const dirtyState = {
    newKind: 'lane-research',
    researchClis: {},
    researchSetup: {
      fresh: { status: 'setup', folder: '/srv/old-wt', registered: true, defaultCli: 'claude', defaultModel: 'claude-fable-5-2' },
    },
    researchSetupDirty: { repo: 'fresh', folder: '/srv/old-wt', branch: 'feature/x', changedFiles: 3 },
  };
  assert.deepEqual(modals.choiceSummaryFor(dirtyState, 'fresh', 'claude'), {
    title: 'Choose a new Research lane folder',
    desc: 'Leaves /srv/old-wt untouched, registers a new folder beside fresh, and saves your choice on this machine. Commits nothing to fresh.',
  });
});

// Bug it catches (#4502): Shift+Insert failed to trigger clipboard paste, or CT_TERM_PREFS accepted
// out-of-range font sizes or invalid enum values.
test('pasteShortcutAction handles Shift+Insert and CT_TERM_PREFS clamps and validates prefs', () => {
  const window = {};
  new Function('window', PREFS_SRC)(window);
  new Function('window', PASTE_SRC)(window);
  const paste = window.DASH_TERM_PASTE;
  const prefs = window.CT_TERM_PREFS;
  assert.equal(paste.pasteShortcutAction({ type: 'keydown', key: 'Insert', shiftKey: true }, false), 'clipboard');
  assert.equal(paste.pasteShortcutAction({ type: 'keydown', key: 'Insert', shiftKey: true }, true), 'clipboard');
  assert.equal(paste.pasteShortcutAction({ type: 'keydown', key: 'Insert', ctrlKey: true, shiftKey: true }, false), null);
  assert.equal(prefs.FONT_SIZE_MIN, 8);
  assert.equal(prefs.clampFontSize(7), 8);
  assert.equal(prefs.clampFontSize(8), 8);
  assert.equal(prefs.clampFontSize(30), 22);
  assert.equal(prefs.clampFontSize(16.4), 16);
  assert.equal(prefs.clampFontSize('bad'), null);
  assert.deepEqual(prefs.normalizePrefs({
    palette: 'neon',
    fontSize: 99,
    contrast: 'ultra',
    cursorStyle: 'triangle',
    cursorBlink: 'yes',
    ligatures: 1,
    copyOnSelect: 'true',
    macOptionIsMeta: 1,
    splitRatio: 99,
    desktopTabs: 'phone',
    tabletTabs: 'unknown',
    splitOrientation: 'diagonal',
    mobileSizing: 'giant',
  }), {
    palette: 'follow',
    fontSize: 22,
    contrast: 'standard',
    cursorStyle: 'block',
    cursorBlink: true,
    ligatures: false,
    copyOnSelect: false,
    macOptionIsMeta: false,
    splitRatio: 80,
    desktopTabs: 'rows',
    tabletTabs: 'phone',
    splitOrientation: 'horizontal',
    mobileSizing: 'auto',
    viewMode: 'terminal',
  });
  assert.equal(prefs.normalizePrefs({ mobileSizing: 'wide' }).mobileSizing, 'wide');
  assert.equal(prefs.normalizePrefs({ mobileSizing: 'fit' }).mobileSizing, 'fit');
  // splitRatio clamps numeric values into [20, 80] and rounds to integer percent.
  assert.equal(prefs.clampSplitRatio(5), 20);
  assert.equal(prefs.clampSplitRatio(95), 80);
  assert.equal(prefs.clampSplitRatio(57.6), 58);
  assert.equal(prefs.clampSplitRatio('bad'), 50);
  assert.equal(prefs.normalizePrefs({ splitRatio: 62, splitOrientation: 'vertical' }).splitRatio, 62);
  assert.equal(prefs.normalizePrefs({ splitRatio: 62, splitOrientation: 'vertical' }).splitOrientation, 'vertical');
});

// Bug it catches (#4504): split divider key/drag math, orientation labels, or replace candidate filtering
// regressed (wrong axis arrows, out-of-range ratios, divide-by-zero on empty rects, or offering active panes).
test('terminal-split pure helpers handle orientation keys, clamped drags, status hint, and replace filtering', () => {
  const window = {};
  new Function('window', PREFS_SRC)(window);
  new Function('window', SPLIT_SRC)(window);
  const split = window.DASH_TERM_SPLIT;
  assert.equal(split.orientationLabel('horizontal'), 'Rows ⇅');
  assert.equal(split.orientationLabel('vertical'), 'Cols ⇄');
  assert.equal(split.splitDividerKeyRatio('ArrowLeft', 50, 'horizontal'), 45);
  assert.equal(split.splitDividerKeyRatio('ArrowRight', 78, 'horizontal'), 80);
  assert.equal(split.splitDividerKeyRatio('ArrowUp', 50, 'horizontal'), null);
  assert.equal(split.splitDividerKeyRatio('ArrowUp', 50, 'vertical'), 45);
  assert.equal(split.splitDividerKeyRatio('ArrowDown', 22, 'vertical'), 27);
  assert.equal(split.splitDividerKeyRatio('ArrowLeft', 50, 'vertical'), null);
  assert.equal(split.splitDividerKeyRatio('Home', 70, 'horizontal'), 50);
  assert.equal(split.splitDividerKeyRatio('Home', 30, 'vertical'), 50);
  assert.equal(split.computeDragRatio({ startRatio: 50, startX: 500, startY: 0, clientX: 600, clientY: 0, width: 1000, height: 600, orientation: 'horizontal' }), 60);
  assert.equal(split.computeDragRatio({ startRatio: 50, startX: 0, startY: 300, clientX: 0, clientY: 600, width: 1000, height: 600, orientation: 'vertical' }), 80);
  assert.equal(split.computeDragRatio({ startRatio: 50, startX: 0, startY: 0, clientX: 100, clientY: 100, width: 0, height: 0, orientation: 'horizontal' }), null);
  assert.equal(split.splitStatusHint(58, false), '58% / 42% · Double-click divider to equalize');
  assert.equal(split.splitStatusHint(58, true), '');
  assert.deepEqual(
    split.replaceCandidates([{ id: 'a' }, { id: 'b' }, { id: 'c' }], ['a', 'c']).map((s) => s.id),
    ['b'],
  );
});

// Bug it catches (#4503): Auto sizing ignored attachedCount, passive mode sent resize frames,
// or wsUrlForSession omitted ?passive=1 when passive=true.
test('terminal-ws sizing helpers map Auto/Fit/Wide, gate hidden/passive resizes, and build ?passive=1 URLs', () => {
  const ws = loadWs();
  const loc = { protocol: 'https:', host: 'board.example.com:8443' };
  assert.equal(ws.wsUrlForSession('s1', loc, { passive: true, cols: 120, rows: 36 }), 'wss://board.example.com:8443/ws/term/s1?passive=1');
  assert.equal(ws.wsUrlForSession('s1', loc, { passive: false, cols: 46, rows: 30 }), 'wss://board.example.com:8443/ws/term/s1?cols=46&rows=30');
  assert.equal(ws.sessionAttachedCount({ attachedCount: 2 }), 2);
  assert.equal(ws.sessionAttachedCount({ attachedCount: -1 }), 0);
  assert.equal(ws.sessionAttachedCount({}), 0);
  assert.equal(ws.isPassiveForSession(false, 'wide', { attachedCount: 2 }), false);
  assert.equal(ws.isPassiveForSession(true, 'auto', { attachedCount: 0 }), false);
  assert.equal(ws.isPassiveForSession(true, 'auto', { attachedCount: 1 }), true);
  assert.equal(ws.isPassiveForSession(true, 'fit', { attachedCount: 3 }), false);
  assert.equal(ws.isPassiveForSession(true, 'wide', { attachedCount: 0 }), true);
  // Bug (#4514 slice 1): Chat overlay on mobile must attach passively even with Fit sizing or 0 other viewers.
  assert.equal(ws.isPassiveForSession(true, 'fit', { attachedCount: 0 }, true), true);
  assert.equal(ws.isPassiveForSession(true, 'auto', { attachedCount: 0 }, true), true);
  assert.equal(ws.isPassiveForSession(false, 'fit', { attachedCount: 0 }, true), false);
  assert.equal(ws.canSendResize({ passive: false }, { hidden: false, visibilityState: 'visible' }), true);
  assert.equal(ws.canSendResize({ passive: true }, { hidden: false, visibilityState: 'visible' }), false);
  assert.equal(ws.canSendResize({ passive: false }, { hidden: true, visibilityState: 'hidden' }), false);
  assert.equal(ws.canSendResize({ passive: false }, { hidden: false, visibilityState: 'hidden' }), false);
});

// Bug it catches (#4591): History conversation mode showed wrong controls or failed to hide search/load
// for alternate-screen programs without Chat.
test('historyControlsForMode maps lines, chat, and empty-alt overlay states', () => {
  const hist = loadHistory();
  assert.deepEqual(hist.historyControlsForMode('lines', { lineCount: 2000, loaded: true, alternateOn: false }), {
    title: 'History · Last 2,000 lines',
    moreText: 'Load 10,000 lines',
    moreDisabled: false,
    searchHidden: false,
    moreHidden: false,
    noteHidden: true,
    noteBody: hist.ALT_SCREEN_NOTE,
  });
  assert.deepEqual(hist.historyControlsForMode('lines', { lineCount: 10000, loaded: true, alternateOn: true }), {
    title: 'History · Last 10,000 lines',
    moreText: '10,000 lines loaded',
    moreDisabled: true,
    searchHidden: false,
    moreHidden: false,
    noteHidden: false,
    noteBody: hist.ALT_SCREEN_NOTE,
  });
  assert.deepEqual(hist.historyControlsForMode('chat', { loaded: true, hasMore: true, beforeCursor: 'b1', olderLoading: false }), {
    title: 'History · Conversation',
    moreText: 'Load earlier',
    moreDisabled: false,
    searchHidden: false,
    moreHidden: false,
    noteHidden: false,
    noteBody: hist.CHAT_HISTORY_NOTE,
  });
  assert.equal(hist.historyControlsForMode('chat', { loaded: true, hasMore: false, beforeCursor: null, olderLoading: false }).moreDisabled, true);
  assert.equal(hist.historyControlsForMode('chat', { loaded: true, hasMore: true, beforeCursor: 'b1', olderLoading: true }).moreText, 'Loading…');
  assert.equal(hist.historyControlsForMode('chat', { loaded: true, hasMore: true, beforeCursor: 'b1', olderLoading: true }).moreDisabled, true);
  assert.deepEqual(hist.historyControlsForMode('empty-alt', {}), {
    title: 'History',
    moreText: 'Load 10,000 lines',
    moreDisabled: true,
    searchHidden: true,
    moreHidden: true,
    noteHidden: true,
    noteBody: hist.ALT_SCREEN_NOTE,
  });
});

// Bug it catches (#4591, E1): History conversation formatter broke missing timestamps, duplicated Read prefixes,
// dumped raw Codex JSON/JS/patch input strings on the step line, dropped tool output/pictures,
// included thinking blocks, or failed to attach image-ref metadata.
test('formatChatHistoryLines, formatToolStepLine, and formatHistoryEventTime shape plain-text conversation lines', () => {
  const hist = loadHistory();
  assert.equal(hist.formatHistoryEventTime(''), '');
  assert.equal(hist.formatHistoryEventTime('not-a-date'), '');
  assert.match(hist.formatHistoryEventTime('2026-12-30T14:31:00Z'), /^\d{1,2}:\d{2}\s[AP]M$/);
  assert.equal(hist.formatToolStepLine({ tool: 'Bash', label: 'Run tests', input: { command: 'npm test\n--watch' } }), 'Bash: npm test --watch');
  assert.equal(hist.formatToolStepLine({ tool: 'shell', stepKind: 'run', label: 'pwd', input: '{"cmd":"pwd"}' }), 'shell: pwd');
  assert.equal(hist.formatToolStepLine({ tool: 'shell', stepKind: 'run', label: 'pwd', input: '{broken' }), 'shell: pwd');
  assert.equal(hist.formatToolStepLine({ tool: 'exec', stepKind: 'run', label: 'Script: exec_command', input: 'await tools.exec_command({ cmd: "ls" });\nawait tools.read_file({ path: "a" });' }), 'exec: Script: exec_command');
  assert.equal(hist.formatToolStepLine({ tool: 'exec', stepKind: 'run', label: 'Script: exec_command', input: '{"cmd":"await tools.exec_command({ cmd: \\"ls\\" });"}' }), 'exec: Script: exec_command');
  assert.equal(hist.formatToolStepLine({ tool: 'apply_patch', stepKind: 'edit', label: 'Edited app.py', input: '*** Begin Patch\n*** Update File: /repo/app.py\n@@\n-print(1)\n+print(2)\n*** End Patch' }), 'apply_patch: Edited app.py');
  assert.equal(hist.formatToolStepLine({ tool: 'apply_patch', stepKind: 'edit', label: 'Edited app.py', input: { command: '*** Begin Patch\n-print(1)\n+print(2)' } }), 'apply_patch: Edited app.py');
  assert.equal(hist.formatToolStepLine({ tool: 'Read', label: 'Read app.js', input: { file_path: '/a/app.js' } }), 'Read app.js');
  assert.equal(hist.formatToolStepLine({ tool: 'Edit', label: 'Edited app.js', input: { file_path: '/a/app.js' } }), 'Edited app.js');
  assert.equal(hist.formatToolStepLine({ tool: '', label: '', input: null }), 'Step');

  const ts = '2026-12-30T14:31:00Z';
  const expectedTime = hist.formatHistoryEventTime(ts);
  const lines = hist.formatChatHistoryLines([
    { id: 'u1', kind: 'user', ts, text: 'Check this [Image: source: /tmp/shot.png]' },
    { id: 'm1', kind: 'meta', metaType: 'image-ref', images: [{ ref: 'j:1', name: 'shot.png', mime: 'image/png' }] },
    { id: 'th1', kind: 'thinking', ts, text: 'internal reasoning hidden' },
    { id: 'a1', kind: 'assistant', ts: '', text: 'Checking <b>now</b>' },
    { id: 't1', kind: 'tool', ts, tool: 'Bash', label: 'List files', input: { command: 'ls -1' }, output: 'a.js\nb.js', images: [{ ref: 'j:2', name: 'cap.png' }] },
    { id: 'a2', kind: 'assistant', ts, text: 'Done.', images: [{ ref: 'j:3', name: 'plot.png' }] },
  ], 'Claude Code');

  assert.deepEqual(lines, [
    `You · ${expectedTime}`,
    'Check this',
    'Picture: shot.png',
    '',
    'Claude Code',
    'Checking <b>now</b>',
    '',
    'Bash: ls -1',
    'a.js',
    'b.js',
    'Picture: cap.png',
    '',
    `Claude Code · ${expectedTime}`,
    'Done.',
    'Picture: plot.png',
  ]);
  assert.ok(!lines.join('\n').includes('internal reasoning hidden'));
  assert.deepEqual(hist.formatChatHistoryLines([], 'Claude Code'), []);

  // Bug (#4600 D2-D3): History left [Image 1] in user messages with pictures, stripped markers beyond image count,
  // or hid failed OpenCode idle error meta lines.
  const imgLines = hist.formatChatHistoryLines([
    { id: 'u2', kind: 'user', ts, text: '[Image 1] [Image 2] look', images: [{ ref: 'o:1', name: 'pic.png' }] },
    { id: 'u3', kind: 'user', ts, text: '[Image 1] literal' },
    { id: 'e1', kind: 'meta', metaType: 'error', ts, text: 'This model is not available in your country' },
  ], 'OpenCode');
  assert.deepEqual(imgLines, [
    `You · ${expectedTime}`,
    '[Image 2] look',
    'Picture: pic.png',
    '',
    `You · ${expectedTime}`,
    '[Image 1] literal',
    '',
    'This model is not available in your country',
  ]);
});

// Bug it catches (#4601): History and Chat helpers must hide finished background commands,
// render failed/stopped exit codes clearly, strip matching project names from Conveyor wakes,
// and format ISO/UTC timestamps in the reader's time zone.
test('formatHookDisplay, formatLocalTimestamps, bgCommandLine, and History bg/hook parity', () => {
  const window = { CT_TERM: { hasControlChar: (s) => /[\x00-\x1f\x7f]/.test(s) } };
  new Function('window', PREFS_SRC)(window);
  new Function('window', CHAT_TIME_SRC)(window);
  new Function('window', CHAT_RUN_SRC)(window);
  new Function('window', HISTORY_SRC)(window);
  const run = window.DASH_TERM_CHAT_RUN;
  const hist = window.DASH_TERM_UI ? null : window.DASH_TERM_HISTORY;
  assert.equal(run.bgCommandLine('error', 1), 'Background command failed (exit code 1)');
  assert.equal(run.bgCommandLine('error', null), 'Background command failed');
  assert.equal(run.bgCommandLine('stopped', 143), 'Background command stopped (exit code 143)');

  const isoFmt = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  const tFmt = new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit' });
  const sampleIso = '2026-12-30T15:00:00Z';
  assert.equal(run.formatLocalTimestamps(`since ${sampleIso}`), `since ${isoFmt.format(new Date(sampleIso))}`);
  assert.equal(
    run.formatLocalTimestamps('as of 15:05Z', sampleIso),
    `as of ${tFmt.format(new Date('2026-12-30T15:05:00Z'))}`,
  );

  const wake = {
    id: 'h1', kind: 'meta', metaType: 'hook', hookKind: 'conveyor', ts: sampleIso,
    text: 'Conveyor: conveyor-belt: idle | other: #12 is blocked',
    detail: `Conveyor: conveyor-belt: idle since ${sampleIso}`,
  };
  assert.deepEqual(run.formatHookDisplay(wake, 'conveyor-belt'), {
    headline: 'Conveyor: idle | other: #12 is blocked',
    detail: `Conveyor: conveyor-belt: idle since ${isoFmt.format(new Date(sampleIso))}`,
  });
  assert.equal(run.formatHookDisplay(wake, 'other').headline, 'Conveyor: conveyor-belt: idle | #12 is blocked');
  assert.equal(run.formatHookDisplay(wake, 'third').headline, 'Conveyor: conveyor-belt: idle | other: #12 is blocked');

  const lines = hist.formatChatHistoryLines([
    { id: 'bg-ok', kind: 'meta', metaType: 'task-notification', status: 'ok', text: 'Hidden ok' },
    { id: 'bg-u-ok', kind: 'tool', bgUpdate: true, tool: '', label: '', status: 'ok', output: 'hidden upd' },
    { id: 'bg-u-err', kind: 'tool', bgUpdate: true, tool: '', label: '', status: 'error', exitCode: 2, output: 'boom' },
    { id: 't-fail', kind: 'tool', tool: 'run_command', label: 'build', status: 'error', isError: true, exitCode: 1, output: 'err' },
    { id: 't-stop', kind: 'tool', tool: 'run_command', label: 'watch', status: 'stopped', exitCode: 143, output: '' },
    wake,
  ], 'Antigravity', 'conveyor-belt');
  const joined = lines.join('\n');
  assert.ok(!joined.includes('Hidden ok'));
  assert.ok(!joined.includes('hidden upd'));
  assert.ok(joined.includes('Background command failed (exit code 2)\nboom'));
  assert.ok(joined.includes('run_command: build (failed, exit code 1)'));
  assert.ok(joined.includes('run_command: watch (stopped, exit code 143)'));
  assert.ok(joined.includes('Conveyor: idle | other: #12 is blocked'));
  assert.ok(!joined.includes(sampleIso));

  // E2 + E3: OpenCode bgUpdate matches starting step by callId even with lower rev, keeps id,
  // advances rev past stale replay, and clears Task id / multiline background stubs on empty output.
  const ocStart = {
    id: 'm1:0', kind: 'tool', rev: 1735552800000, callId: 'oc-call-1', tool: 'bash',
    stepKind: 'run', label: 'make', status: 'ok', output: 'Command is still running in the background.\nTask id: "oc-tid-1"',
    ts: '2026-12-30T10:00:00Z',
  };
  const ocUpd = {
    id: 'tool:oc-call-1', kind: 'tool', rev: 3, callId: 'oc-call-1', tool: '', bgUpdate: true,
    status: 'stopped', exitCode: 143, output: '', ts: '2026-12-30T10:00:10Z',
  };
  const merged = run.mergeChatEvents([ocStart], [ocUpd], false);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].id, 'm1:0');
  assert.equal(merged[0].status, 'stopped');
  assert.equal(merged[0].exitCode, 143);
  assert.equal(merged[0].output, '');
  assert.ok(merged[0].rev > ocStart.rev);
  assert.equal(run.mergeChatEvents(merged, [ocStart], false)[0].status, 'stopped');
  // Bug it catches (self-heals hec48bd63f5c2): repeated identical OpenCode bgUpdate from the overlap window
  // incremented rev on every poll, changing eventSigPart() and tearing down the Chat fold DOM node.
  const replayed = run.mergeChatEvents(merged, [ocUpd], false);
  assert.equal(replayed[0].rev, merged[0].rev, 'unchanged bgUpdate must not bump rev');
  assert.equal(replayed[0], merged[0], 'unchanged bgUpdate keeps existing event object');
  const changed = run.mergeChatEvents(replayed, [{ ...ocUpd, output: 'done late' }], false);
  assert.ok(changed[0].rev > replayed[0].rev, 'changed bgUpdate must still bump rev');
  assert.equal(changed[0].output, 'done late');
});

// Bug it catches (#4628): client extractUploadedImages matched refs and paths by file extension,
// so a converted JPEG ref + .png path showed twice in user bubbles (including pending) and History.
test('extractUploadedImages pairs refs and paths by order even when MIME and extension differ', () => {
  const window = { CT_TERM: { hasControlChar: (s) => /[\x00-\x1f\x7f]/.test(s) } };
  new Function('window', CHAT_TIME_SRC)(window);
  new Function('window', CHAT_RUN_SRC)(window);
  const extract = window.DASH_TERM_CHAT_RUN.extractUploadedImages;

  const one = extract({
    text: 'Check [Image: source: /tmp/shot-114.png]',
    images: [{ ref: 'j:1', mime: 'image/jpeg', size: 120 }],
  });
  assert.equal(one.length, 1);
  assert.equal(one[0].ref, 'j:1');
  assert.equal(one[0].alt, 'shot-114.png');

  const oneAtt = extract({
    text: 'Check',
    attachments: [{ path: '/tmp/up.png', name: 'up.png' }],
    images: [{ ref: 'j:2', mime: 'image/jpeg', size: 120 }],
  });
  assert.equal(oneAtt.length, 1);
  assert.equal(oneAtt[0].ref, 'j:2');
  assert.equal(oneAtt[0].alt, 'up.png');

  const two = extract({
    text: 'Two',
    attachments: ['/tmp/first.png', '/tmp/second.png'],
    images: [
      { ref: 'j:3', mime: 'image/jpeg', size: 120 },
      { ref: 'j:4', mime: 'image/png', size: 120 },
    ],
  });
  assert.deepEqual(two.map((i) => [i.ref, i.alt]), [['j:3', 'first.png'], ['j:4', 'second.png']]);

  const mismatch = extract({
    text: 'Extra path',
    attachments: ['/tmp/pair0.png', '/tmp/extra1.png'],
    images: [{ ref: 'j:5', mime: 'image/jpeg', size: 120 }],
  });
  assert.deepEqual(mismatch.map((i) => [i.ref || null, i.path || null, i.alt]), [
    ['j:5', null, 'pair0.png'],
    [null, '/tmp/extra1.png', 'extra1.png'],
  ]);

  const sameType = extract({
    text: 'Pending two pngs',
    attachments: ['/tmp/a.png', '/tmp/b.png'],
  });
  assert.deepEqual(sameType.map((i) => i.path), ['/tmp/a.png', '/tmp/b.png']);
});

// Bug it catches (#4670): Chat messages/runs/steps omitted timestamps, forced en-US 12h,
// omitted the year for prior years, invented now for missing ts, or rebuilt DOM nodes for elapsed updates.
test('terminal-chat-time formats device-zone dates, handles missing/prior-year ts, and updates active elapsed in place', () => {
  const window = {};
  new Function('window', CHAT_TIME_SRC)(window);
  const T = window.DASH_TERM_CHAT_TIME;

  const sameYearIso = '2026-12-30T23:52:14Z';
  const prevYearIso = '2025-12-30T23:52:14Z';
  const nowMs = Date.parse('2026-12-31T01:00:00Z');
  const dtFmt = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  const dtyFmt = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });
  const tFmt = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
  const fullFmt = new Intl.DateTimeFormat(undefined, {
    month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit', second: '2-digit', timeZoneName: 'short',
  });

  assert.equal(T.formatChatTime(Date.parse(sameYearIso), { nowMs }), dtFmt.format(new Date(sameYearIso)));
  assert.equal(T.formatChatTime(Date.parse(prevYearIso), { nowMs }), dtyFmt.format(new Date(prevYearIso)));
  assert.equal(T.formatChatTime(Date.parse(sameYearIso), { withDate: false, nowMs }), tFmt.format(new Date(sameYearIso)));
  assert.equal(T.formatChatTimeFull(Date.parse(sameYearIso)), fullFmt.format(new Date(sameYearIso)));

  assert.ok(Number.isNaN(T.parseChatTsMs(null)));
  assert.ok(Number.isNaN(T.parseChatTsMs('')));
  assert.ok(Number.isNaN(T.parseChatTsMs(undefined)));
  assert.ok(Number.isNaN(T.parseChatTsMs('not-a-date')));

  // Minimal DOM stub for createChatTimeEl and updateActiveTimes.
  const linkChild = (parent, child) => {
    child.parentNode = parent;
    if (!Object.prototype.hasOwnProperty.call(child, 'nextSibling')) {
      Object.defineProperty(child, 'nextSibling', {
        configurable: true,
        get() {
          if (!this.parentNode) return null;
          const idx = this.parentNode.children.indexOf(this);
          return idx >= 0 && idx + 1 < this.parentNode.children.length ? this.parentNode.children[idx + 1] : null;
        },
      });
    }
    return child;
  };
  const makeNode = (tag) => ({
    tagName: tag.toUpperCase(),
    nodeType: 1,
    className: '',
    dateTime: '',
    title: '',
    textContent: '',
    dataset: {},
    children: [],
    parentNode: null,
    get lastChild() { return this.children.length ? this.children[this.children.length - 1] : null; },
    append(...items) {
      for (const it of items) {
        this.children.push(linkChild(this, typeof it === 'string' ? { nodeType: 3, nodeValue: it } : it));
      }
    },
    removeChild(child) {
      const idx = this.children.indexOf(child);
      if (idx >= 0) {
        this.children.splice(idx, 1);
        child.parentNode = null;
      }
      return child;
    },
    querySelector(sel) {
      if (sel === 'time') return this.children.find((c) => c.tagName === 'TIME') || null;
      return null;
    },
  });
  const doc = {
    createElement: makeNode,
    createTextNode: (v) => ({ nodeType: 3, nodeValue: v }),
  };

  assert.equal(T.createChatTimeEl(doc, null, { nowMs }), null);
  assert.equal(T.createChatTimeEl(doc, '', { nowMs }), null);
  assert.equal(T.createChatTimeEl(doc, 'bad-ts', { nowMs }), null);

  const timeEl = T.createChatTimeEl(doc, sameYearIso, { nowMs });
  assert.equal(timeEl.tagName, 'TIME');
  assert.equal(timeEl.dateTime, new Date(sameYearIso).toISOString());
  assert.equal(timeEl.title, fullFmt.format(new Date(sameYearIso)));
  assert.equal(timeEl.textContent, dtFmt.format(new Date(sameYearIso)));

  const startMs = Date.parse('2026-12-30T23:50:00Z');
  const runTime = makeNode('span');
  runTime.dataset.runStartMs = String(startMs);
  runTime.dataset.runDoneSec = '5';
  T.appendTimeWithDur(doc, runTime, startMs, '5s', { nowMs: startMs + 5000 });
  const origTimeNode = runTime.children[0];
  const origTextNode = runTime.children[1];
  const root = {
    ownerDocument: doc,
    querySelectorAll(sel) {
      if (sel === '[data-run-start-ms]') return [runTime];
      return [];
    },
  };
  T.updateActiveTimes(root, startMs + 12000);
  assert.equal(runTime.children[0], origTimeNode, 'must keep original <time> node');
  assert.equal(runTime.children[1], origTextNode, 'must mutate trailing text node in place');
  assert.equal(origTextNode.nodeValue, '\u00a0· 12s');
});

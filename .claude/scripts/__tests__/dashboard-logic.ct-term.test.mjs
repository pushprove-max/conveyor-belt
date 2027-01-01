// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the xterm.js terminal adapter (parts/ct-term.js, window.CT_TERM, #3754).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { JSDOM } from 'jsdom';

const TERM_OSC52_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-osc52.js', import.meta.url), 'utf8');
const TERM_SEARCH_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-search.js', import.meta.url), 'utf8');
const STATUS_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-status.js', import.meta.url), 'utf8');
const SRC = ['ct-term-links.js', 'ct-term-prefs.js', 'ct-term-webgl.js', 'ct-term-queue.js', 'ct-term.js'].map((file) =>
  readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8')).join('\n');
const TERMINAL_UI_SRC = readFileSync(new URL('../../dashboard/terminal-ui.js', import.meta.url), 'utf8');
const TERMINAL_PANES_SRC = readFileSync(new URL('../../dashboard/terminal-panes.js', import.meta.url), 'utf8');
const TERMINAL_FIND_SRC = readFileSync(new URL('../../dashboard/terminal-find.js', import.meta.url), 'utf8');
const TERMINAL_PASTE_SRC = readFileSync(new URL('../../dashboard/terminal-paste.js', import.meta.url), 'utf8');
const TERMINAL_TOUCHSELECT_SRC = readFileSync(new URL('../../dashboard/terminal-touchselect.js', import.meta.url), 'utf8');
const TERMINAL_CONTEXT_SRC = readFileSync(new URL('../../dashboard/terminal-context.js', import.meta.url), 'utf8');
const XTERM_JS = readFileSync(new URL('../../dashboard/vendor/xterm/xterm.js', import.meta.url), 'utf8');
const FIT_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-fit.js', import.meta.url), 'utf8');
const WEBLINKS_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-web-links.js', import.meta.url), 'utf8');
const UNICODE11_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-unicode11.js', import.meta.url), 'utf8');
const WEBGL_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-webgl.js', import.meta.url), 'utf8');
const SEARCH_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-search.js', import.meta.url), 'utf8');
const IMAGE_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-image.js', import.meta.url), 'utf8');
const LIGATURES_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-ligatures.js', import.meta.url), 'utf8');
const PROGRESS_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-progress.js', import.meta.url), 'utf8');
const PROGRAM_STATUS_JS = readFileSync(new URL('../../dashboard/vendor/xterm/addon-program-status.js', import.meta.url), 'utf8');
const ESC = '\u001b';
// Copy vm-realm objects into this realm so deepStrictEqual compares values rather than Object.prototype.
const plain = (x) => (x && typeof x === 'object' ? { ...x } : x);

test('agent status rejects stale activity on faults and uses OSC only while connected', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  const resolve = window.CT_TERM_STATUS.resolveSessionAgentStatus;
  const session = { agentState: 'waiting', agentDetail: 'ask\u202e\nnow' };
  const entry = { programStatus: { state: 'done' } };
  assert.deepEqual(plain(resolve(session, entry, 'idle')), { state: 'waiting', label: 'ask now' });
  assert.equal(resolve(session, entry, 'connected').state, 'done');
  entry.programStatus = { state: 'error' };
  assert.equal(resolve(session, entry, 'connected').state, 'error');
  for (const status of ['ended', 'exited', 'error', 'connecting', 'disconnected']) {
    assert.equal(resolve(session, entry, status), null);
  }
  assert.equal(resolve({ ...session, dead: true }, entry, 'connected'), null);
  assert.equal(resolve({ agentState: 'unknown' }, null, 'idle'), null);
});

test('embedded activity reports connected OSC overrides without counting disconnected waits', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  const sessions = ['a', 'b', 'c'].map(id => ({ id, agentState: 'waiting' }));
  const tabs = new Map([
    ['a', { status: 'connected', programStatus: { state: 'working' } }],
    ['b', { status: 'disconnected' }],
  ]);
  const { sessionActivity, countWaitingSessions } = window.CT_TERM_STATUS;
  const activity = sessionActivity(sessions, tabs);
  assert.equal(countWaitingSessions(sessions, tabs), 1);
  assert.deepEqual(JSON.parse(JSON.stringify(activity)), {
    waitingCount: 1, waitingSessions: [sessions[2]], attached: [{ id: 'a', agentState: 'working' }],
    rows: [{ id: 'a', agentState: 'working' }, { id: 'b', agentState: null }, sessions[2]],
  });
});

// Bug it catches (#4733): the terminal page dropped the server's time of a build host's wait, so its alerts had none.
test('sessionActivity() keeps the time of a wait from the server, but not over a wait the terminal reported', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  const session = { id: 'host-a', agentState: 'waiting', waitingSince: '2026-12-31T12:00:10Z' };
  const since = (entry) => window.CT_TERM_STATUS.sessionActivity([session], new Map(entry ? [['host-a', entry]] : [])).waitingSessions[0].waitingSince;
  assert.equal(since(), '2026-12-31T12:00:10Z');
  assert.equal(since({ status: 'connected', programStatus: { state: 'blocked' }, programWaitAt: '2026-12-31T12:00:20Z' }), '2026-12-31T12:00:20Z');
  // Bug: the page dropped waitingBy, so no later alert could be told to be newer than a wait with no known time.
  const late = { id: 'host-b', agentState: 'waiting', waitingBy: '2026-12-31T12:00:13Z' };
  assert.equal(window.CT_TERM_STATUS.sessionActivity([late], new Map()).waitingSessions[0].waitingBy, late.waitingBy);
});

// Bug it catches: a CLI that reports a turn by OSC 7501 and by its hooks gave two alerts for it, when the server's row
// came after the next turn began or before the late report; or another pane's own turn lost its alert.
test('a turn that the program and the server both report gives one alert, and another pane keeps its own', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-notify-rules.js', import.meta.url), 'utf8'), { window });
  const R = window.CT_NOTIFY_RULES;
  const prefs = { enabled: true, events: { terminal: true } };
  const working = { id: 'a', agentState: 'working' };
  const ended = (at) => ({ agentDoneAt: at, agentJustDone: true });
  const live = (state) => ({ status: 'connected', programStatus: { state }, programDoneAt: '2026-12-31T11:00:02.500Z' });
  const alerts = (...polls) => {
    const seen = new Set();
    let prev = [working];
    return polls.map(([session, entry]) => {
      const { rows } = window.CT_TERM_STATUS.sessionActivity([session], new Map([['a', entry]]), 3600_000);
      R.rearmTerminalSeen(rows, seen, prev);
      const events = R.terminalDiff(prev, rows, prefs, seen, null);
      prev = rows;
      for (const event of events) seen.add(event.key);
      return events.length;
    });
  };
  const told = { ...working, ...ended('2026-12-31T12:00:03Z') };
  assert.deepEqual(alerts([working, live('done')], [told, live('working')]), [1, 0], 'the next turn began before the poll');
  assert.deepEqual(alerts([told, { status: 'connected', programStatus: { state: 'working' } }], [told, live('done')]), [1, 0], 'a late report');
  const split = { ...working, ...ended('2026-12-31T12:00:04Z'), paneCount: 2 };
  const pane = { ...working, paneCount: 2 };
  assert.deepEqual(alerts([pane, live('done')], [split, live('done')]), [1, 1], 'another pane finished two seconds later');
  assert.deepEqual(alerts([split, live('working')], [split, live('done')]), [1, 1], 'another pane finished first');
});

// Bugs it catches: in a split session, the report of a pane that then closed took the alert of the pane that stayed (F1),
// also when that pane opened and closed between two polls (E1), and a turn that the program and its hook both reported
// gave a browser alert and a push (F3), also when another pane closed before the poll (E3). Or the turn of a CLI took the
// alert of another program in its pane (F2, E2), or a browser that was suspended gave an old alert (E4).
test('a program report and a server end are one turn only at about the same time, whatever panes open or close', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-notify-rules.js', import.meta.url), 'utf8'), { window });
  const S = window.CT_TERM_STATUS;
  const R = window.CT_NOTIFY_RULES;
  const prefs = { enabled: true, events: { terminal: true } };
  const t0 = Date.parse('2026-12-31T12:00:00.300Z');
  // states: what the program reports, from the row that the page had before. polls: [seconds after the report, the
  // server's row]. Gives who shows each alert: this page alone, or the server too.
  const alertsFrom = (before, states, ...polls) => {
    const split = { id: 'a', agentState: 'working', agentSource: 'hook', paneCount: 2, ...before };
    const entry = { status: 'connected', programStatus: null };
    const seen = new Set();
    let prev = [split];
    const out = [];
    const sync = (session) => {
      const { rows } = S.sessionActivity([session], new Map([['a', entry]]), 0);
      R.rearmTerminalSeen(rows, seen, prev);
      for (const event of R.terminalDiff(prev, rows, prefs, seen, null)) {
        seen.add(event.key);
        out.push(event.onlyHere ? 'page' : 'server');
      }
      prev = rows;
    };
    for (const state of states) {
      S.stampProgramDone(entry, split, { state }, t0);
      entry.programStatus = { state };
      sync(split);
    }
    for (const [sec, more] of polls) {
      const row = { ...split, ...more };
      S.settleHeldTurns(entry, row, 0, t0 + sec * 1000);
      sync(row);
    }
    return out;
  };
  const turn = ['working', 'done'];
  const alerts = (...polls) => alertsFrom({}, turn, ...polls);
  const ended = (at, more) => ({ agentState: 'done', agentDoneAt: at, agentJustDone: true, ...more });
  const left = ended('2026-12-31T12:00:03Z', { paneCount: undefined });
  assert.deepEqual(alerts([4, left], [11, left]), ['server', 'page'], 'F1: the other pane closed, and this one finished');
  const both = ended('2026-12-31T12:00:00Z');
  assert.deepEqual(alerts([4, both], [11, both], [16, { paneCount: undefined }]), ['server'], 'F3: one turn, also after its pane closed');
  const older = ended('2026-12-31T12:00:05Z', { agentMoreDone: [{ agentDoneAt: '2026-12-31T12:00:00Z', agentJustDone: true }] });
  assert.deepEqual(alerts([6, older], [11, older]), ['server', 'server'], 'F3: another pane has the newest turn');
  const other = ended('2026-12-31T12:00:03Z');
  assert.deepEqual(alerts([4, other], [11, other]), ['server', 'page'], 'another pane finished three seconds later');
  const shell = { paneCount: undefined, agentSource: 'pane' };
  assert.deepEqual(alertsFrom(shell, turn, [4, left]), ['page', 'server'], 'E1: a pane opened, reported and closed between polls');
  assert.deepEqual(alertsFrom(shell, turn, [4, both]), ['page'], 'a pane opened after the report: one turn');
  assert.deepEqual(alertsFrom(shell, turn, [6, older]), ['page', 'server'], 'a pane opened after the report, and it has the newest turn');
  assert.deepEqual(alertsFrom({ paneCount: undefined }, turn, [4, left], [11, left]), ['server', 'page'], 'E2: the CLI in the same pane finished its own turn');
  assert.deepEqual(alertsFrom({}, [...turn, ...turn], [4, both], [11, both]), ['server', 'page'], 'E2: one server end settles one of two reports');
  const closed = { ...both, paneCount: undefined };
  assert.deepEqual(alerts([4, closed], [11, closed]), ['server'], 'E3: another pane closed before the poll');
  assert.deepEqual(alerts([75, { ...both, agentState: 'idle', agentJustDone: undefined }]), [], 'E4: first poll after the minute');
  assert.deepEqual(alerts([70, {}]), ['page'], 'a slowed hidden tab polls once a minute');
  assert.deepEqual(alerts([300, {}]), [], 'E4: a suspended browser, and no hook has the turn');
});

test('attached alerts keep the OSC 7501 wait reason with or without a program title', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  const { normalizeProgramStatus, sessionActivity } = window.CT_TERM_STATUS;
  const session = { id: 'a', agentState: 'waiting', agentDetail: 'permission' };
  for (const title of [undefined, 'Deploy']) {
    const programStatus = normalizeProgramStatus([{ state: 'blocked', kind: 'permission', title }]);
    const tabs = new Map([['a', { status: 'connected', programStatus }]]);
    assert.equal(sessionActivity([session], tabs).attached[0].agentDetail, 'permission');
  }
});

function dispatchTouch(env, term, type, x, y, id = 1) {
  const ev = new env.window.Event(type, { cancelable: true });
  ev.touches = type === 'touchend' ? [] : [{ identifier: id, clientX: x, clientY: y }];
  term.element.dispatchEvent(ev);
  return ev;
}

function makeEnv({ visibility = 'visible', proposedDims = { cols: 120, rows: 40 } } = {}) {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>');
  const { window } = dom;
  const doc = window.document;
  let visState = visibility;
  Object.defineProperty(doc, 'visibilityState', { configurable: true, get: () => visState });

  const focusCalls = [];
  const openCalls = [];
  const clipboardWrites = [];
  let clipboardReads = 0;
  let clipboardImpl = {
    writeText(text) { clipboardWrites.push(text); return Promise.resolve(); },
    readText() { clipboardReads += 1; return Promise.resolve('SECRET'); },
  };
  let clipboardAccesses = 0;
  Object.defineProperty(window.navigator, 'clipboard', {
    configurable: true,
    get() {
      clipboardAccesses += 1;
      return clipboardImpl;
    },
  });
  window.open = (url, target, features) => {
    openCalls.push({ url, target, features });
    return null;
  };
  window.DASH_FOCUS = {
    focusQuiet(el) { focusCalls.push({ kind: 'quiet', el }); },
    focusInto(el) { focusCalls.push({ kind: 'into', el }); },
  };

  let nextTimerId = 1;
  const timers = new Map();
  window.setTimeout = (fn, ms) => {
    const id = nextTimerId++;
    timers.set(id, { fn, ms });
    return id;
  };
  window.clearTimeout = (id) => { timers.delete(id); };

  vm.runInNewContext(TERMINAL_UI_SRC, { window, document: doc, URL });
  vm.runInNewContext(TERM_OSC52_SRC, { window, document: doc, URL });
  vm.runInNewContext(TERM_SEARCH_SRC, { window, document: doc, URL });
  vm.runInNewContext(STATUS_SRC, { window });
  vm.runInNewContext(TERMINAL_TOUCHSELECT_SRC, { window, document: doc, URL });
  vm.runInNewContext(SRC, { window, document: doc, URL });

  const host = doc.getElementById('host');
  const terms = [];
  const fits = [];
  const webLinks = [];
  const unicode11s = [];
  const searches = [];
  const programStatuses = [];

  class FakeTerminal {
    constructor(opts) {
      this.opts = opts;
      this.options = { ...opts };
      this.opened = false;
      this.disposed = false;
      this.resizes = [];
      this.writes = [];
      this.writeCallbacks = [];
      this.syncWrite = false;
      this.writeReply = null;
      this.dataListeners = new Set();
      this.userInputListeners = new Set();
      this.titleListeners = new Set();
      this.csiHandlers = [];
      this.escHandlers = [];
      this.oscHandlers = new Map();
      this.dataSubDisposed = false;
      this.titleSubDisposed = false;
      this.addons = [];
      this.bareFocusCalls = 0;
      this.selectionActive = false;
      this.selectedText = '';
      this.selections = [];
      this.clearSelectionCalls = 0;
      this.customKeyHandler = null;
      this.unicode = {
        activeVersion: '6',
        registered: null,
        register(provider) { this.registered = provider; },
      };
      this.buffer = { active: { viewportY: 0 } };
      this.modes = { mouseTrackingMode: 'none' };
      this.scrollLinesCalls = [];
      this.listenerCounts = new Map();
      this._core = {
        coreService: {
          onUserInput: (cb) => {
            this.userInputListeners.add(cb);
            return { dispose: () => { this.userInputListeners.delete(cb); } };
          },
        },
        _renderService: {
          dimensions: { css: { cell: { width: 8, height: 16 } } },
          handleCharSizeChangedCalls: 0,
          handleCharSizeChanged() { this.handleCharSizeChangedCalls += 1; },
        },
        _charSizeService: {
          measureCalls: 0,
          measure() { this.measureCalls += 1; },
        },
      };
      this.parser = {
        registerOscHandler: (ident, cb) => {
          this.oscHandlers.set(ident, cb);
          return { dispose: () => this.oscHandlers.delete(ident) };
        },
        registerCsiHandler: (id, cb) => {
          const entry = { id, cb, disposed: false };
          this.csiHandlers.push(entry);
          return { dispose: () => { entry.disposed = true; } };
        },
        registerEscHandler: (id, cb) => {
          const entry = { id, cb, disposed: false };
          this.escHandlers.push(entry);
          return { dispose: () => { entry.disposed = true; } };
        },
      };
      this.onData = (cb) => {
        this.dataListeners.add(cb);
        return { dispose: () => { this.dataSubDisposed = true; this.dataListeners.delete(cb); } };
      };
      this.onTitleChange = (cb) => {
        this.titleListeners.add(cb);
        return { dispose: () => { this.titleSubDisposed = true; this.titleListeners.delete(cb); } };
      };
      this.emitData = (d) => { for (const cb of this.dataListeners) cb(d); };
      this.emitUserInput = (d) => {
        for (const cb of this.userInputListeners) cb(d);
        this.emitData(d);
      };
      this.emitTitle = (t) => { for (const cb of this.titleListeners) cb(t); };
      this.triggerOsc = (ident, data) => this.oscHandlers.get(ident)?.(data);
      this.triggerCsi = (prefix, final, params, intermediates) => {
        for (const h of this.csiHandlers) {
          if (!h.disposed && h.id.prefix === prefix && h.id.intermediates === intermediates && h.id.final === final) {
            h.cb(params);
          }
        }
      };
      this.triggerEsc = (final) => {
        for (const h of this.escHandlers) {
          if (!h.disposed && h.id.final === final) h.cb();
        }
      };
      terms.push(this);
    }
    open(el) {
      this.opened = true;
      this.element = doc.createElement('div');
      this.element.className = 'xterm';
      const origAdd = this.element.addEventListener.bind(this.element);
      const origRem = this.element.removeEventListener.bind(this.element);
      this.element.addEventListener = (type, fn, opts) => {
        this.listenerCounts.set(type, (this.listenerCounts.get(type) || 0) + 1);
        return origAdd(type, fn, opts);
      };
      this.element.removeEventListener = (type, fn, opts) => {
        this.listenerCounts.set(type, Math.max(0, (this.listenerCounts.get(type) || 0) - 1));
        return origRem(type, fn, opts);
      };
      this.screen = doc.createElement('div');
      this.screen.className = 'xterm-screen';
      this.screen.getBoundingClientRect = () => ({ left: 10, top: 20, width: 640, height: 384 });
      this.textarea = doc.createElement('textarea');
      this.textarea.focus = () => { this.bareFocusCalls += 1; };
      this.element.appendChild(this.screen);
      this.element.appendChild(this.textarea);
      el.appendChild(this.element);
    }
    attachCustomKeyEventHandler(fn) {
      this.customKeyHandler = fn;
    }
    hasSelection() { return this.selectionActive; }
    getSelection() { return this.selectedText; }
    clearSelection() { this.clearSelectionCalls += 1; this.selectionActive = false; this.selectedText = ''; this.selections = []; }
    select(col, row, length) { this.selectionActive = length > 0; this.selections.push({ col, row, length }); }
    scrollLines(n) { this.scrollLinesCalls.push(n); }
    write(chunk, cb) {
      this.writes.push(chunk.slice());
      if (this.writeReply !== null) this.emitData(this.writeReply);
      if (this.syncWrite) {
        if (cb) cb();
      } else if (cb) {
        this.writeCallbacks.push(cb);
      }
    }
    paste(text) { this.emitData(text); }
    resize(cols, rows) { this.resizes.push({ cols, rows }); }
    loadAddon(addon) {
      this.addons.push(addon);
      addon.activate(this);
    }
    dispose() { this.disposed = true; }
  }

  class FakeFitAddon {
    constructor() { this.activated = false; this.disposed = false; fits.push(this); }
    activate(t) { this.activated = Boolean(t); }
    proposeDimensions() { return proposedDims; }
    dispose() { this.disposed = true; }
  }

  class FakeWebLinksAddon {
    constructor(handler, options) {
      this.handler = handler;
      this.options = options;
      this.activated = false;
      this.disposed = false;
      webLinks.push(this);
    }
    activate(t) { this.activated = Boolean(t); }
    dispose() { this.disposed = true; }
  }

  class FakeUnicode11Addon {
    constructor() { this.activated = false; this.disposed = false; unicode11s.push(this); }
    activate(t) {
      this.activated = Boolean(t);
      t.unicode.register({ version: '11' });
    }
    dispose() { this.disposed = true; }
  }

  class FakeSearchAddon {
    constructor() {
      this.activated = false;
      this.disposed = false;
      this.calls = [];
      this.cleared = 0;
      this.returnVal = true;
      this.throwErr = null;
      searches.push(this);
    }
    activate(t) { this.activated = Boolean(t); }
    findNext(term, opts) {
      this.calls.push({ method: 'findNext', term, opts: opts ? { ...opts } : undefined });
      if (this.throwErr) throw this.throwErr;
      return this.returnVal;
    }
    findPrevious(term, opts) {
      this.calls.push({ method: 'findPrevious', term, opts: opts ? { ...opts } : undefined });
      if (this.throwErr) throw this.throwErr;
      return this.returnVal;
    }
    clearDecorations() { this.cleared += 1; }
    dispose() { this.disposed = true; }
  }

  class FakeProgramStatusAddon {
    constructor() {
      this.activated = false;
      this.disposed = false;
      this.subDisposed = false;
      this.listeners = new Set();
      programStatuses.push(this);
    }
    onChange(cb) {
      this.listeners.add(cb);
      return { dispose: () => { this.subDisposed = true; this.listeners.delete(cb); } };
    }
    emit(records) { for (const cb of this.listeners) cb(records); }
    activate(t) { this.activated = Boolean(t); }
    dispose() { this.disposed = true; this.listeners.clear(); }
  }

  const makeAdapter = (extra = {}) => window.CT_TERM.createTermAdapter({
    win: window,
    doc,
    Terminal: FakeTerminal,
    FitAddon: FakeFitAddon,
    WebLinksAddon: FakeWebLinksAddon,
    Unicode11Addon: FakeUnicode11Addon,
    SearchAddon: FakeSearchAddon,
    ProgramStatusAddon: FakeProgramStatusAddon,
    encode: (s) => new TextEncoder().encode(s),
    ...extra,
  });

  const setVisibility = (next) => {
    visState = next;
    doc.dispatchEvent(new window.Event('visibilitychange'));
  };

  const fireTimers = () => {
    for (const [id, entry] of Array.from(timers.entries())) {
      timers.delete(id);
      entry.fn();
    }
  };

  return {
    dom, window, doc, host, CT: window.CT_TERM, terms, fits, webLinks, unicode11s, searches, programStatuses,
    focusCalls, openCalls, clipboardWrites, timers, fireTimers, makeAdapter, setVisibility,
    getClipboardReads: () => clipboardReads,
    getClipboardAccesses: () => clipboardAccesses,
    setClipboard: (next) => { clipboardImpl = next; },
    cleanup: () => window.close(),
  };
}

function setMouseMetrics(term) {
  const screen = term.element.querySelector('.xterm-screen');
  const dims = term._core._renderService.dimensions;
  for (const unit of [dims.css, dims.device]) {
    Object.assign(unit.cell, { width: 8, height: 16 });
    Object.assign(unit.canvas, { width: term.cols * 8, height: term.rows * 16 });
  }
  Object.defineProperty(term._core._charSizeService, 'hasValidSize', { get: () => true });
  screen.getBoundingClientRect = () => ({ left: 0, top: 0, ...dims.css.canvas });
  const { MouseEvent } = screen.ownerDocument.defaultView;
  const mouse = (type, x, y = 5, shiftKey = false, target = screen) => target.dispatchEvent(new MouseEvent(type, {
    bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0, detail: 1,
    buttons: type === 'mouseup' ? 0 : 1, shiftKey,
  }));
  return { screen, mouse };
}

function makeRealXtermEnv({ hostClass = '', scripts = [] } = {}) {
  const hostAttr = hostClass ? ` class="${hostClass}"` : '';
  const dom = new JSDOM(`<!doctype html><html><body><div id="host"${hostAttr}></div></body></html>`, {
    runScripts: 'outside-only',
  });
  const { window } = dom;
  const rafs = new Map();
  let nextRaf = 1;
  window.matchMedia = () => ({ matches: false, addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {} });
  window.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  window.requestAnimationFrame = (cb) => { const id = nextRaf++; rafs.set(id, cb); return id; };
  window.cancelAnimationFrame = (id) => { rafs.delete(id); };
  try {
    window.eval(XTERM_JS);
    window.eval(FIT_JS);
    window.eval(WEBLINKS_JS);
    window.eval(UNICODE11_JS);
    for (const s of scripts) window.eval(s);
    window.eval(TERM_OSC52_SRC);
    window.eval(TERM_SEARCH_SRC);
    window.eval(STATUS_SRC);
    window.eval(TERMINAL_TOUCHSELECT_SRC);
    window.eval(SRC);
  } catch (err) {
    window.close();
    throw err;
  }
  return { dom, window, doc: window.document, host: window.document.getElementById('host'), rafs, cleanup: () => window.close() };
}

// Bug it catches (#3754): mount dropped 10k scrollback cap, cursorBlink: true default (or override),
// FitAddon/WebLinksAddon loading, or theme/fontSize/fontFamily forwarding.
test('mount applies 10k scrollback, cursorBlink default/override, options, and loads FitAddon + WebLinksAddon', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const dark = { background: '#0b0e14', foreground: '#e6ebf4' };
    await adapter.mount(env.host, {
      terminalOptions: { scrollback: 99999, theme: dark, fontSize: 13, fontFamily: 'monospace' },
    });
    const term = env.terms[0];
    assert.equal(term.opts.scrollback, 10000);
    assert.equal(term.opts.cursorBlink, true);
    assert.equal(term.opts.fontSize, 13);
    assert.equal(term.opts.fontFamily, 'monospace');
    assert.deepEqual(plain(term.opts.theme), dark);
    assert.equal(term.opts.linkHandler.allowNonHttpProtocols, true);
    assert.equal(env.fits[0].activated, true);
    assert.equal(env.webLinks[0].activated, true);
    assert.equal(term.opened, true);

    const adapter2 = env.makeAdapter();
    await adapter2.mount(env.host, { terminalOptions: { cursorBlink: false } });
    assert.equal(env.terms[1].opts.cursorBlink, false);
    adapter.dispose();
    adapter2.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): links open non-http(s) or control-char URIs, omit noopener,noreferrer,
// or fire accidentally at the end of a drag-selection.
test('single-click http(s) links enforce noopener,noreferrer, block unsafe schemes, and suppress drag-select', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const oscActivate = term.opts.linkHandler.activate;
    const webActivate = env.webLinks[0].handler;

    // Plain single click opens http(s) links with noopener,noreferrer.
    oscActivate({}, 'HTTPS://Example.COM/docs');
    webActivate({}, 'http://127.0.0.1:8080/status');
    assert.deepEqual(env.openCalls, [
      { url: 'https://example.com/docs', target: '_blank', features: 'noopener,noreferrer' },
      { url: 'http://127.0.0.1:8080/status', target: '_blank', features: 'noopener,noreferrer' },
    ]);

    // Unsafe schemes, control chars, and relative URLs are blocked.
    env.openCalls.length = 0;
    for (const bad of [
      'javascript:alert(1)',
      'data:text/html,<script>alert(1)</script>',
      'java\tscript:alert(1)',
      'vbscript:msgbox(1)',
      'file:///etc/passwd',
      'mailto:user@example.com',
      '/relative/path',
      'ftp://example.com/file',
    ]) {
      oscActivate({}, bad);
      webActivate({}, bad);
    }
    assert.deepEqual(env.openCalls, []);

    // Active selection suppresses link activation.
    term.selectionActive = true;
    oscActivate({}, 'https://example.com/selected');
    assert.deepEqual(env.openCalls, []);

    // Clean single click after selection clears opens again.
    term.selectionActive = false;
    oscActivate({}, 'https://example.com/clean');
    assert.deepEqual(env.openCalls, [
      { url: 'https://example.com/clean', target: '_blank', features: 'noopener,noreferrer' },
    ]);

    // Right click suppresses link activation.
    env.openCalls.length = 0;
    webActivate({ button: 2 }, 'https://example.com/right-click');
    assert.deepEqual(env.openCalls, []);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4052): small moves leaked a press to tmux and stale hover lost clicks after scrolling.
test('terminal link clicks survive motion and output, while tmux receives drags and plain clicks', async () => {
  const env = makeRealXtermEnv();
  const { window, doc, host, rafs } = env;
  let term;
  class SpyTerminal extends window.Terminal {
    constructor(opts) { super(opts); term = this; }
  }
  const adapter = window.CT_TERM.createTermAdapter({ win: window, doc, Terminal: SpyTerminal });
  try {
    const opened = [];
    const inputs = [];
    window.open = url => opened.push(url);
    adapter.onUserInput(data => inputs.push(data));
    await adapter.mount(host, { cols: 80, rows: 24 });
    // Default mount (no opts.inputMode) still opts out of AutoFill and text correction (#4546 D6).
    for (const [k, v] of [['autocomplete', 'off'], ['autocorrect', 'off'], ['autocapitalize', 'off'], ['spellcheck', 'false'], ['data-1p-ignore', 'true'], ['data-lpignore', 'true'], ['data-bwignore', 'true'], ['data-form-type', 'other']]) {
      assert.equal(term.textarea.getAttribute(k), v, `term.textarea ${k}`);
    }
    assert.equal(term.textarea.getAttribute('name'), null);
    assert.equal(term.textarea.getAttribute('id'), null);
    const { screen, mouse } = setMouseMetrics(term);
    const write = data => new Promise(resolve => adapter.write(data, resolve));
    const url = 'https://example.com/a';
    await write(`${ESC}[?1002h${ESC}[?1006h${url}`);
    for (const distance of [0, 5, 12]) {
      mouse('mousedown', 6);
      await write(`${ESC}[4;1Hprogress ${distance}`);
      if (distance) mouse('mousemove', 6 + distance);
      mouse('mouseup', 6 + distance);
      assert.deepEqual(opened.splice(0), [url]);
      assert.deepEqual(inputs, []);
    }

    const row = screen.appendChild(doc.createElement('span'));
    mouse('mousedown', 6, 5, false, row);
    await write(' more');
    row.remove();
    mouse('mousemove', 204);
    mouse('mouseup', 6);
    assert.deepEqual(inputs.splice(0), [`${ESC}[<0;1;1M`, `${ESC}[<32;26;1M`, `${ESC}[<0;1;1m`]);
    mouse('mousedown', 204);
    mouse('mouseup', 204);
    assert.deepEqual(inputs.splice(0), [`${ESC}[<0;26;1M`, `${ESC}[<0;26;1m`]);
    assert.deepEqual(opened, []);

    // A wheel report makes tmux repaint the pane under a stationary pointer.
    mouse('mousemove', 204);
    screen.dispatchEvent(new window.WheelEvent('wheel', { bubbles: true, deltaY: -120, clientX: 204, clientY: 5 }));
    assert.ok(inputs.splice(0).some(data => data.startsWith(`${ESC}[<64;`)));
    const next = 'https://example.com/b';
    const repaint = `${ESC}[1;26H${ESC}]8;;${next}\x07${'x'.repeat(62)}${ESC}]8;;\x07`;
    await write(repaint);
    for (const [id, cb] of [...rafs]) {
      rafs.delete(id);
      cb(16);
    }
    assert.ok(screen.classList.contains('xterm-cursor-pointer'));
    mouse('mousedown', 204);
    // A new OSC 8 ID on redraw must not turn this click into a tmux drag.
    await write(repaint);
    mouse('mouseup', 204);
    mouse('mousedown', 636);
    mouse('mousemove', 6, 20);
    mouse('mouseup', 6, 20);
    assert.deepEqual(opened.splice(0), [next, next]);
    // A redraw before crossing the wrap used to send a drag instead of opening the link.
    mouse('mousedown', 636);
    await write(repaint);
    mouse('mousemove', 6, 20);
    mouse('mouseup', 6, 20);
    assert.deepEqual(inputs, []);
    assert.deepEqual(opened.splice(0), [next]);
    mouse('mousedown', 204, 5, true);
    mouse('mouseup', 204, 5, true);
    assert.deepEqual(opened, []);
    assert.deepEqual(inputs, []);
  } finally {
    adapter.dispose();
    env.cleanup();
  }
});

test('tmux cut OSC 8 links in older messages open beyond the first letter without absorbing nearby text', async () => {
  const env = makeRealXtermEnv();
  const { window, doc, host } = env;
  let term;
  class SpyTerminal extends window.Terminal {
    constructor(opts) { super(opts); term = this; }
  }
  const adapter = window.CT_TERM.createTermAdapter({ win: window, doc, Terminal: SpyTerminal, sessionId: 'ct-abc123' });
  try {
    const opened = [];
    window.open = url => opened.push(url);
    await adapter.mount(host, { cols: 80, rows: 24 });
    const { mouse } = setMouseMetrics(term);
    const write = data => new Promise(resolve => adapter.write(data, resolve));
    const cut = (name, style = '4;34') =>
      `${ESC}[${style}m${ESC}]8;;file:///reports/${name}.md\x07r${ESC}]8;;\x07eports/${name}.md${ESC}[0m`;
    const a = '/api/terms/ct-abc123/file?path=%2Freports%2Fa.md';
    const b = '/api/terms/ct-abc123/file?path=%2Freports%2Fb.md';
    const click = (col, row = 0) => {
      mouse('mousedown', col * 8 + 4, row * 16 + 5);
      mouse('mouseup', col * 8 + 4, row * 16 + 5);
      return opened.splice(0);
    };
    const wrapped = `${ESC}[3;78H${cut('a')}`;
    await write(`${cut('a')}, ${cut('b')} normal\r\n${cut('a', '34')}${wrapped}`);
    mouse('mousemove', 44);
    const { range } = term._core._linkifier.value._currentLink.link;
    assert.deepEqual([range.start.x, range.end.x], [1, 12]);
    for (const col of [0, 5, 11]) assert.deepEqual(click(col), [a]);
    assert.deepEqual(click(12), []);
    assert.deepEqual(click(13), []);
    assert.deepEqual(click(20), [b]);
    assert.deepEqual(click(28), []);
    assert.deepEqual(click(5, 1), []);
    assert.deepEqual(click(5, 3), [a]);
    mouse('mousedown', 636, 37);
    await write(wrapped);
    mouse('mousemove', 4, 53);
    mouse('mouseup', 4, 53);
    assert.deepEqual(opened.splice(0), [a]);

    // An explicit line break at the right edge also continues the link, until the style changes.
    await write(`${ESC}[5;69H${cut('a')}\r\n${ESC}[4;34mmore${ESC}[44mstop${ESC}[0m`);
    assert.deepEqual(click(3, 5), [a]);
    assert.deepEqual(click(4, 5), []);

    // Plain paths were inert without OSC 8, and must not take over URLs or non-files.
    const route = (path, line) => [`/api/terms/ct-abc123/file?path=${encodeURIComponent(path)}${line ? `&line=${line}#L${line}` : ''}`];
    await write(`${ESC}[7;1Hreports/a.md /x/a.ts:12-20 (./b/c.html).\r\nand/or 12/26 https://example.com/reports/a.md`);
    assert.deepEqual(opened, []);
    assert.deepEqual(click(5, 6), route('reports/a.md'));
    assert.deepEqual(click(25, 6), route('/x/a.ts', 12));
    assert.deepEqual(click(30, 6), route('./b/c.html'));
    assert.deepEqual(click(38, 6), []);
    assert.deepEqual(click(2, 7), []);
    assert.deepEqual(click(9, 7), []);
    assert.deepEqual(click(40, 7), ['https://example.com/reports/a.md']);
    await write(`${ESC}[9;78H../notes/a.md#L12 ~/x/y.js:12`);
    assert.deepEqual(click(78, 8), route('../notes/a.md', 12));
    assert.deepEqual(click(13, 9), route('../notes/a.md', 12));
    assert.deepEqual(click(25, 9), route('~/x/y.js', 12));

    // Interior punctuation used to turn a path or a URL tail into a different file.
    const address = 'https://github.com/o/r/blob/main/app/(shop)/cart/page.tsx';
    await write(`${ESC}[11;1Happ/[slug]/page.tsx [slug]/a,b;c.ts\r\n${address}`);
    assert.deepEqual(click(15, 10), route('app/[slug]/page.tsx'));
    assert.deepEqual(click(32, 10), route('[slug]/a,b;c.ts'));
    assert.ok(click(address.length - 2, 11).every(url => url === address));

    // A compiler column or grep text after the line number used to hide the path.
    await write('\r\nsrc/a.ts:12:5 src/a.ts:12:import x');
    assert.deepEqual(click(4, 12), route('src/a.ts', 12));
    assert.deepEqual(click(18, 12), route('src/a.ts', 12));

    // A wrapper can span words or several files. Each click must send just its own path.
    const lines = [
      '(see reports/a.md)', '(reports/a.md, reports/b.md)', 'Read(reports/a.md)',
      '[plan](reports/a.md)', 'src/a.ts(12,5)', '"reports/a.md."', '|reports/a.md|',
      'a/b.md,c/d.md', 'one,two/a.test.ts',
    ];
    await write(`\r\n${lines.join('\r\n')}`);
    for (const [i, line] of lines.entries()) {
      for (const path of ['reports/a.md', 'reports/b.md', 'src/a.ts', 'a/b.md', 'c/d.md', 'one,two/a.test.ts']) {
        if (line.includes(path)) assert.deepEqual(click(line.indexOf(path) + 2, 13 + i), route(path, path === 'src/a.ts' ? 12 : null), line);
      }
    }

    // A dotted route component truncated the path, and a Markdown label became part of it.
    await write(`\r\napp/[...slug]/page.tsx pages/[...slug].tsx [src/app](src/app/page.tsx)`);
    assert.deepEqual(click(8, 22), route('app/[...slug]/page.tsx'));
    assert.deepEqual(click(32, 22), route('pages/[...slug].tsx'));
    assert.deepEqual(click(62, 22), route('src/app/page.tsx'));

    // Trailing punctuation hid both bare files and files with line numbers.
    await write('\r\nReading reports/a.md... src/a.ts:12... app/[...slug,rest]/page.tsx');
    assert.deepEqual(click(12, 23), route('reports/a.md'));
    assert.deepEqual(click(34, 23), route('src/a.ts', 12));
    assert.deepEqual(click(50, 23), route('app/[...slug,rest]/page.tsx'));

    // Quotes inside JSON and possessives hid links. An apostrophe inside a name must survive.
    await write(`${ESC}[1;1H${ESC}[2K{"path":"reports/a.md","line":3} reports/a.md's reports/it's.md`);
    assert.deepEqual(click(12), route('reports/a.md'));
    assert.deepEqual(click(39), route('reports/a.md'));
    assert.deepEqual(click(54), route("reports/it's.md"));
  } finally {
    adapter.dispose();
    env.cleanup();
  }
});

// Bug it catches (#3865): OSC 8 file:// links fail to route through /api/terms/<id>/file in a new tab,
// accept foreign hostnames, or allow javascript: links through after allowNonHttpProtocols is enabled.
test('OSC 8 file:// links open through /api/terms/<id>/file for empty, localhost, or session host only', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter({ sessionId: 'ct-abc123', sessionHost: 'build-box' });
    await adapter.mount(env.host);
    const oscActivate = env.terms[0].opts.linkHandler.activate;

    oscActivate({}, 'file:///srv/repo/reports/x.html');
    oscActivate({}, 'file://localhost/tmp/a%20b.md');
    oscActivate({}, 'file://BUILD-BOX/srv/repo/out.pdf');
    assert.deepEqual(env.openCalls, [
      {
        url: '/api/terms/ct-abc123/file?path=%2Fsrv%2Frepo%2Freports%2Fx.html',
        target: '_blank',
        features: 'noopener,noreferrer',
      },
      {
        url: '/api/terms/ct-abc123/file?path=%2Ftmp%2Fa%20b.md',
        target: '_blank',
        features: 'noopener,noreferrer',
      },
      {
        url: '/api/terms/ct-abc123/file?path=%2Fsrv%2Frepo%2Fout.pdf',
        target: '_blank',
        features: 'noopener,noreferrer',
      },
    ]);

    // Dropped line fragments opened the mockup. Invalid lines must not send a bad query.
    const base = '/api/terms/ct-abc123/file?path=%2Ftmp%2Fterminal.html';
    env.openCalls.length = 0;
    for (const hash of ['#L178', '#L178-L179', '#L178-179']) {
      oscActivate({}, 'file:///tmp/terminal.html' + hash);
      assert.equal(env.openCalls.pop().url, base + '&line=178#L178', hash);
    }
    for (const hash of ['#top', '#L0', '#L99999999', '#L178-L99999999']) {
      oscActivate({}, 'file:///tmp/terminal.html' + hash);
      assert.equal(env.openCalls.pop().url, base, hash);
    }
    for (const bad of [
      'file://other-host/etc/passwd',
      'file:///tmp/bad%00name.html',
      'file:///tmp/bad%ZZ.html',
      'javascript:alert(1)',
      'data:text/html,<script>alert(1)</script>',
    ]) {
      oscActivate({}, bad);
    }
    assert.deepEqual(env.openCalls, []);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3994): loadAddons() omitted urlRegex when constructing WebLinksAddon, so vendored
// addon-web-links.js matched only http(s) and ignored plain-text file:// links (including Markdown links).
test('WebLinksAddon receives file:// urlRegex and real addon routes or rejects plain-text file:// links', async () => {
  const fakeEnv = makeEnv();
  try {
    const adapter = fakeEnv.makeAdapter({ sessionId: 'ct-abc123', sessionHost: 'build-box' });
    await adapter.mount(fakeEnv.host);
    const opts = fakeEnv.webLinks[0].options;
    assert.equal(Object.prototype.toString.call(opts && opts.urlRegex), '[object RegExp]', 'WebLinksAddon must receive { urlRegex }');
    assert.equal(opts.urlRegex.flags.includes('g'), false, 'urlRegex must not carry global flag state');
    for (const sample of [
      'http://127.0.0.1:8080/status',
      'https://example.com/docs',
      'file:///srv/repo/reports/x.html',
      'FILE:///srv/repo/reports/x.html',
    ]) {
      assert.equal(opts.urlRegex.exec(sample)?.[0], sample);
    }
    assert.equal(opts.urlRegex.exec('[mockup](file:///path/to/file.html)')?.[0], 'file:///path/to/file.html');
    adapter.dispose();
  } finally {
    fakeEnv.cleanup();
  }

  const env = makeRealXtermEnv();
  const { window, doc, host } = env;
  try {
    const openCalls = [];
    window.open = (url, target, features) => {
      openCalls.push({ url, target, features });
      return null;
    };
    let mountedTerm = null;
    const providers = [];
    class SpyTerminal extends window.Terminal {
      constructor(options) {
        super(options);
        mountedTerm = this;
      }
      registerLinkProvider(provider) {
        providers.push(provider);
        return super.registerLinkProvider(provider);
      }
    }
    const readLineLinks = (lineNum, provider = providers[0]) =>
      new Promise((resolve) => provider.provideLinks(lineNum, (links) => resolve(links || [])));

    const adapter = window.CT_TERM.createTermAdapter({
      win: window,
      doc,
      Terminal: SpyTerminal,
      sessionId: 'ct-abc123',
      sessionHost: 'build-box',
    });
    await adapter.mount(host, { cols: 120, rows: 20 });
    assert.equal(providers.length, 1);

    const lines = [
      'file:///srv/repo/reports/x.html',
      'file://localhost/tmp/a%20b.md',
      'file://BUILD-BOX/srv/repo/out.pdf',
      'FILE:///srv/repo/upper.html',
      '[mockup](file:///path/to/file.html)',
      'file://other-host/etc/passwd',
      'file:///tmp/bad%00name.html',
      'file:///tmp/bad%ZZ.html',
      'https://example.com/ok',
    ];
    await new Promise((resolve) => { adapter.write(`${lines.join('\r\n')}\r\n`, resolve); });

    const matched = [];
    for (let i = 1; i <= lines.length; i += 1) {
      const links = await readLineLinks(i);
      assert.equal(links.length, 1, `expected 1 link on line ${i}: ${lines[i - 1]}`);
      matched.push(links[0]);
    }
    assert.equal(matched[4].text, 'file:///path/to/file.html');

    for (let i = 0; i < 5; i += 1) matched[i].activate({}, matched[i].text);
    assert.deepEqual(openCalls, [
      { url: '/api/terms/ct-abc123/file?path=%2Fsrv%2Frepo%2Freports%2Fx.html', target: '_blank', features: 'noopener,noreferrer' },
      { url: '/api/terms/ct-abc123/file?path=%2Ftmp%2Fa%20b.md', target: '_blank', features: 'noopener,noreferrer' },
      { url: '/api/terms/ct-abc123/file?path=%2Fsrv%2Frepo%2Fout.pdf', target: '_blank', features: 'noopener,noreferrer' },
      { url: '/api/terms/ct-abc123/file?path=%2Fsrv%2Frepo%2Fupper.html', target: '_blank', features: 'noopener,noreferrer' },
      { url: '/api/terms/ct-abc123/file?path=%2Fpath%2Fto%2Ffile.html', target: '_blank', features: 'noopener,noreferrer' },
    ]);

    // Foreign host, control char, and invalid percent-encoding are still blocked by safeFileUrl().
    openCalls.length = 0;
    for (let i = 5; i < 8; i += 1) matched[i].activate({}, matched[i].text);
    assert.deepEqual(openCalls, []);

    // Drag off a file link in a plain shell to select from the original press.
    const { mouse } = setMouseMetrics(mountedTerm);
    mouse('mousedown', 2);
    mouse('mousemove', 340);
    mouse('mouseup', 340);
    assert.equal(mountedTerm.getSelection().trim(), lines[0]);
    assert.deepEqual(openCalls, []);

    mountedTerm.select(0, 0, 5);
    assert.equal(mountedTerm.hasSelection(), true);
    matched[0].activate({}, matched[0].text);
    assert.deepEqual(openCalls, []);

    mountedTerm.clearSelection();
    matched[8].activate({}, matched[8].text);
    assert.deepEqual(openCalls, [
      { url: 'https://example.com/ok', target: '_blank', features: 'noopener,noreferrer' },
    ]);
    adapter.dispose();

    // Without sessionId, plain-text file:// links match but remain blocked by safeFileUrl().
    openCalls.length = 0;
    providers.length = 0;
    const noSessionAdapter = window.CT_TERM.createTermAdapter({ win: window, doc, Terminal: SpyTerminal });
    await noSessionAdapter.mount(host, { cols: 120, rows: 10 });
    await new Promise((resolve) => { noSessionAdapter.write('file:///srv/repo/reports/x.html\r\n', resolve); });
    const noSessionLinks = await readLineLinks(1);
    assert.equal(noSessionLinks.length, 1);
    noSessionLinks[0].activate({}, noSessionLinks[0].text);
    assert.deepEqual(openCalls, []);
    noSessionAdapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): Shift+Enter loses Shift in legacy/modifyOtherKeys/Kitty modes, or Shift+Tab is swallowed.
test('Shift+Enter encodes legacy, modifyOtherKeys, and Kitty sequences; Shift+Tab passes through to xterm', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));

    const sendKey = (props) => {
      let prevented = false;
      const ret = term.customKeyHandler({
        type: 'keydown',
        shiftKey: false, ctrlKey: false, altKey: false, metaKey: false, isComposing: false,
        preventDefault: () => { prevented = true; },
        ...props,
      });
      return { ret, prevented };
    };

    // Legacy mode sends ESC + CR.
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: true }), { ret: false, prevented: true });

    // Plain Enter and Shift+Tab pass through to xterm's native Keyboard.ts handler.
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: false }), { ret: true, prevented: false });
    assert.deepEqual(sendKey({ key: 'Tab', shiftKey: true }), { ret: true, prevented: false });

    // modifyOtherKeys level 1 sends CSI 27;2;13~.
    term.triggerCsi('>', 'm', [4, 1]);
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: true }), { ret: false, prevented: true });

    // Kitty keyboard protocol push/pop switches between CSI 13;2u and previous mode.
    term.triggerCsi('>', 'u', [1]);
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: true }), { ret: false, prevented: true });
    term.triggerCsi('<', 'u', [1]);
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: true }), { ret: false, prevented: true });
    term.triggerCsi('>', 'm', [4, 0]);
    assert.deepEqual(sendKey({ key: 'Enter', shiftKey: true }), { ret: false, prevented: true });

    assert.deepEqual(inputs, [`${ESC}\r`, `${ESC}[27;2;13~`, `${ESC}[13;2u`, `${ESC}[27;2;13~`, `${ESC}\r`]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): touch devices cannot drag-select text, scroll cancels miss timer cleanup,
// or dispose() leaks pending touch timers and DOM listeners.
test('touch selection handles long-press, forward/backward drag with viewportY, scroll cancel, and dispose cleanup', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    env.fireTimers();
    const term = env.terms[0];
    term.buffer.active.viewportY = 5;

    // Rect is left=10, top=20, cell=8x16 -> (26, 52) is col=2, screenRow=2, bufferRow=7.
    dispatchTouch(env, term, 'touchstart', 26, 52);
    assert.equal(env.timers.size, 1);
    env.fireTimers();
    assert.deepEqual(plain(term.selections.at(-1)), { col: 2, row: 7, length: 1 });

    // Forward drag to col=5, screenRow=2 (bufferRow=7) -> length 4.
    const fwd = dispatchTouch(env, term, 'touchmove', 50, 52);
    assert.equal(fwd.defaultPrevented, true);
    assert.deepEqual(plain(term.selections.at(-1)), { col: 2, row: 7, length: 4 });

    // Backward drag to col=0, screenRow=2 (bufferRow=7) -> start col=0, length 3.
    dispatchTouch(env, term, 'touchmove', 10, 52);
    assert.deepEqual(plain(term.selections.at(-1)), { col: 0, row: 7, length: 3 });
    dispatchTouch(env, term, 'touchend', 10, 52);

    // Moving before long-press fires cancels the timer and takes over as terminal touch scroll.
    dispatchTouch(env, term, 'touchstart', 26, 52);
    const scrollMove = dispatchTouch(env, term, 'touchmove', 26, 80);
    assert.equal(scrollMove.defaultPrevented, true);
    assert.equal(env.timers.size, 0);
    assert.deepEqual(term.scrollLinesCalls, [-1]);

    // Pending timer and all DOM listeners are cleared on dispose().
    dispatchTouch(env, term, 'touchstart', 26, 52);
    assert.equal(env.timers.size, 1);
    adapter.dispose();
    assert.equal(env.timers.size, 0);
    for (const [type, count] of term.listenerCounts.entries()) {
      assert.equal(count, 0, `${type} listener leaked on dispose`);
    }
    assert.equal(term.dataSubDisposed, true);
    assert.equal(term.titleSubDisposed, true);
    assert.ok(term.csiHandlers.every((h) => h.disposed), 'all CSI handlers must dispose');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3856, #4503): one-finger drag on a mouse-tracking session sent SGR wheel without DECSET 1006,
// failed to fall back to legacy X10/VT200 wheel, shifted rows by viewportY, or exceeded 10 steps per touchmove.
test('touch drag with mouse tracking sends SGR wheel only with DECSET 1006 and falls back to legacy wheel otherwise', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    env.fireTimers();
    const term = env.terms[0];
    term.modes.mouseTrackingMode = 'vt200';
    term.buffer.active.viewportY = 5;

    // Without DECSET 1006, emit legacy X10/VT200 wheel: ESC [ M (btn+32) (col+33) (row+33).
    dispatchTouch(env, term, 'touchstart', 26, 52);
    const legacyDown = dispatchTouch(env, term, 'touchmove', 26, 100);
    assert.equal(legacyDown.defaultPrevented, true);
    assert.deepEqual(inputs, [`${ESC}[M` + String.fromCharCode(64 + 32, 2 + 33, 5 + 33)].flatMap((s) => [s, s, s]));
    inputs.length = 0;
    const legacyUp = dispatchTouch(env, term, 'touchmove', 26, 52);
    assert.equal(legacyUp.defaultPrevented, true);
    assert.deepEqual(inputs, [`${ESC}[M` + String.fromCharCode(65 + 32, 2 + 33, 2 + 33)].flatMap((s) => [s, s, s]));
    dispatchTouch(env, term, 'touchend', 26, 52);

    // Enable DECSET 1006 (SGR mouse) -> emits SGR wheel with 1-based screen coordinates.
    inputs.length = 0;
    term.triggerCsi('?', 'h', [1006]);
    dispatchTouch(env, term, 'touchstart', 26, 52);
    const down = dispatchTouch(env, term, 'touchmove', 26, 100);
    assert.equal(down.defaultPrevented, true);
    assert.equal(env.timers.size, 0);
    assert.deepEqual(inputs, [`${ESC}[<64;3;6M`, `${ESC}[<64;3;6M`, `${ESC}[<64;3;6M`]);

    // Drag up 3 cell heights (100 -> 52): screenRow=2 (1-based 3).
    const up = dispatchTouch(env, term, 'touchmove', 26, 52);
    assert.equal(up.defaultPrevented, true);
    assert.deepEqual(inputs, [
      `${ESC}[<64;3;6M`, `${ESC}[<64;3;6M`, `${ESC}[<64;3;6M`,
      `${ESC}[<65;3;3M`, `${ESC}[<65;3;3M`, `${ESC}[<65;3;3M`,
    ]);
    assert.deepEqual(term.scrollLinesCalls, []);

    // A 15-cell jump in one touchmove caps at 10 wheel sequences; the next 1-cell move sends 1.
    inputs.length = 0;
    dispatchTouch(env, term, 'touchmove', 26, 52 + 15 * 16);
    assert.equal(inputs.length, 10);
    dispatchTouch(env, term, 'touchmove', 26, 52 + 16 * 16);
    assert.equal(inputs.length, 11);
    dispatchTouch(env, term, 'touchend', 26, 52 + 16 * 16);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4503): DECSET 1006 stayed stale after ?1006l, ?1016h, DECSTR, RIS, or resetTerminalModes,
// or legacy X10/VT200 wheel emitted bytes > 127 that UTF-8 JSON userInput expands into two bytes (col >= 95).
test('DECSET 1006 toggles and resets across mode changes and legacy wheel skips non-ASCII coordinates', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 250, rows: 10 });
    const term = env.terms[0];
    term.modes.mouseTrackingMode = 'x10';

    const dragOne = (x = 26) => {
      inputs.length = 0;
      dispatchTouch(env, term, 'touchstart', x, 52);
      dispatchTouch(env, term, 'touchmove', x, 20);
      dispatchTouch(env, term, 'touchend', x, 20);
      return [...inputs];
    };
    const assertWheelPrefix = (x, prefix) => {
      const got = dragOne(x);
      assert.ok(got.length > 0, `expected non-empty wheel sequences starting with ${JSON.stringify(prefix)}`);
      assert.ok(got.every((d) => d.startsWith(prefix)), `expected prefix ${JSON.stringify(prefix)}, got ${JSON.stringify(got)}`);
    };

    // Legacy col 94 (x = 10 + 94*8 = 762 -> cx = 127) stays ASCII and emits; col 95 (cx = 128) and col 225 (cx = 258) emit nothing.
    assertWheelPrefix(762, `${ESC}[M`);
    assert.deepEqual(dragOne(770), []);
    assert.deepEqual(dragOne(1810), []);
    // Combined ?1000;1006h enables SGR mouse (handles col > 94 cleanly).
    term.triggerCsi('?', 'h', [1000, 1006]);
    assertWheelPrefix(1810, `${ESC}[<65;226;`);
    // ?1006l disables SGR mouse and falls back to legacy wheel.
    term.triggerCsi('?', 'l', [1006]);
    assertWheelPrefix(26, `${ESC}[M`);
    // ?1016;1006h enables SGR (last wins); ?1016h disables cell SGR.
    term.triggerCsi('?', 'h', [1016, 1006]);
    assertWheelPrefix(26, `${ESC}[<65;`);
    term.triggerCsi('?', 'h', [1016]);
    assertWheelPrefix(26, `${ESC}[M`);
    // DECSTR, RIS, and resetTerminalModes clear SGR mouse.
    term.triggerCsi('?', 'h', [1006]);
    term.triggerCsi(undefined, 'p', [], '!');
    assertWheelPrefix(26, `${ESC}[M`);
    term.triggerCsi('?', 'h', [1006]);
    term.triggerEsc('c');
    assertWheelPrefix(26, `${ESC}[M`);
    term.triggerCsi('?', 'h', [1006]);
    adapter.resetTerminalModes();
    assertWheelPrefix(26, `${ESC}[M`);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3856): with mouse tracking off, one-finger drag did not call scrollLines,
// or long-press selection started scrolling or emitting session input.
test('touch drag with mouse tracking off calls scrollLines and long press still selects without scrolling or sending input', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    term.modes.mouseTrackingMode = 'none';

    // Drag down 3 cell heights (scroll up, older lines) -> scrollLines(-1) x3.
    dispatchTouch(env, term, 'touchstart', 26, 52);
    const down = dispatchTouch(env, term, 'touchmove', 26, 100);
    assert.equal(down.defaultPrevented, true);
    assert.deepEqual(term.scrollLinesCalls, [-1, -1, -1]);
    assert.deepEqual(inputs, []);

    // Drag up 3 cell heights (scroll down, newer lines) -> scrollLines(1) x3.
    dispatchTouch(env, term, 'touchmove', 26, 52);
    assert.deepEqual(term.scrollLinesCalls, [-1, -1, -1, 1, 1, 1]);
    assert.deepEqual(inputs, []);
    dispatchTouch(env, term, 'touchend', 26, 52);

    // Long press still selects cells and neither scrolls nor sends session input.
    term.scrollLinesCalls.length = 0;
    dispatchTouch(env, term, 'touchstart', 26, 52);
    env.fireTimers();
    const selMove = dispatchTouch(env, term, 'touchmove', 26, 100);
    assert.equal(selMove.defaultPrevented, true);
    assert.ok(term.selections.length >= 2);
    assert.deepEqual(term.scrollLinesCalls, []);
    assert.deepEqual(inputs, []);
    dispatchTouch(env, term, 'touchend', 26, 100);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3779 D4): mobile Copy had no adapter.getSelection() hook or returned stale/non-string
// values before mount or after dispose().
test('adapter.getSelection returns selected text when mounted and empty string otherwise', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    assert.equal(adapter.getSelection(), '');
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    assert.equal(adapter.getSelection(), '');
    term.selectedText = 'copied output\nline 2';
    assert.equal(adapter.getSelection(), 'copied output\nline 2');
    term.selectedText = null;
    assert.equal(adapter.getSelection(), '');
    term.selectedText = 'after null';
    assert.equal(adapter.getSelection(), 'after null');
    adapter.dispose();
    assert.equal(adapter.getSelection(), '');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): onTitleChange events are dropped or continue firing after dispose().
test('onTitleChange forwards terminal title updates and unsubscribes cleanly on dispose', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const titles = [];
    const unsub = adapter.onTitleChange((t) => titles.push(t));
    term.emitTitle('build — bash');
    unsub();
    term.emitTitle('ignored');
    adapter.onTitleChange((t) => titles.push(t));
    term.emitTitle('after-resub');
    adapter.dispose();
    term.emitTitle('after-dispose');
    assert.deepEqual(titles, ['build — bash', 'after-resub']);
  } finally {
    env.cleanup();
  }
});

// Bug it catches: unclamped dimensions on mount(), resize(), or fit() trigger 0-size or huge PTY resizes.
test('mount, resize, and fit clamp dimensions and ignore non-finite resize values', async () => {
  const env = makeEnv({ proposedDims: { cols: 900, rows: 0 } });
  try {
    Object.defineProperty(env.host, 'clientWidth', { configurable: true, get: () => 4200 });
    Object.defineProperty(env.host, 'clientHeight', { configurable: true, get: () => 600 });
    const adapter = env.makeAdapter();
    const initial = await adapter.mount(env.host, { cols: 0, rows: 999 });
    assert.deepEqual(plain(initial), { cols: 2, rows: 200 });
    assert.equal(env.terms[0].opts.cols, 2);
    assert.equal(env.terms[0].opts.rows, 200);

    assert.deepEqual(plain(adapter.resize(80.9, 24.7)), { cols: 80, rows: 24 });
    assert.deepEqual(plain(adapter.resize(1000, -3)), { cols: 500, rows: 1 });
    assert.deepEqual(plain(adapter.resize(Number.NaN, 30)), { cols: 500, rows: 1 });
    assert.deepEqual(plain(adapter.fit()), { cols: 500, rows: 1 });
    assert.deepEqual(env.terms[0].resizes, [
      { cols: 80, rows: 24 },
      { cols: 500, rows: 1 },
      { cols: 500, rows: 1 },
    ]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: oversized single write() calls exceed 16 KiB, lose byte order, fire onDone early or twice,
// double-decrement credit on duplicate acks, or alias caller buffers.
test('write chunks payloads at 16 KiB, copies input bytes, fires onDone once, and ignores duplicate chunk acks', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];
    const src = new Uint8Array(40 * 1024);
    for (let i = 0; i < src.length; i += 1) src[i] = i & 0xff;
    const expected = src.slice();
    let doneCount = 0;

    adapter.write(src, () => { doneCount += 1; });
    src.fill(0xaa); // Mutate caller buffer immediately after enqueueing.
    const srcWrites = term.writes.slice();
    assert.deepEqual(srcWrites.map((c) => c.byteLength), [16384, 16384, 8192]);
    assert.equal(doneCount, 0);

    const cb0 = term.writeCallbacks.shift();
    const cb1 = term.writeCallbacks.shift();
    const cb2 = term.writeCallbacks.shift();
    cb0();
    cb0(); // Duplicate ack must not double-decrement credit.
    assert.equal(doneCount, 0);
    // 24 KiB remains after cb0; 240 KiB reaches 264 KiB (>= 256 KiB) only without a duplicate decrement (8 + 240 = 248 KiB).
    assert.equal(adapter.write(new Uint8Array(240 * 1024)), false);
    assert.deepEqual(bp, [true]);

    cb1();
    assert.equal(doneCount, 0);

    cb2();
    cb2(); // Duplicate ack on the last chunk must not fire onDone twice.
    assert.equal(doneCount, 1);
    const got = new Uint8Array(expected.length);
    let off = 0;
    for (const c of srcWrites) { got.set(c, off); off += c.byteLength; }
    assert.deepEqual(got, expected);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: missing 256 KiB / 64 KiB hysteresis floods WebSocket backpressure or releases too early above 64 KiB.
test('write enforces 256 KiB high / 64 KiB low credit backpressure hysteresis', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];
    let doneCount = 0;

    assert.equal(adapter.write(new Uint8Array(256 * 1024), () => { doneCount += 1; }), false);
    assert.deepEqual(bp, [true]);

    // Drain 11 chunks (176 KiB): 80 KiB remains (> 64 KiB), so backpressure stays asserted.
    for (let i = 0; i < 11; i += 1) term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true]);
    assert.equal(doneCount, 0);

    // 12th chunk drops remaining bytes to exactly 64 KiB, releasing backpressure once.
    term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true, false]);

    while (term.writeCallbacks.length > 0) term.writeCallbacks.shift()();
    assert.equal(doneCount, 1);
    assert.deepEqual(bp, [true, false]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: synchronous write() callbacks cause recursive overflow or drop user input triggered in onDone.
test('write drains synchronous callbacks cleanly and normalizes empty, string, and ArrayBuffer inputs', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    term.syncWrite = true;
    let emptyDone = 0;
    let bigDone = 0;
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));

    assert.equal(adapter.write('', () => { emptyDone += 1; }), true);
    assert.equal(emptyDone, 1);
    assert.equal(term.writes.length, 0);

    assert.equal(adapter.write('hi'), true);
    assert.equal(adapter.write(new Uint8Array([65, 66]).buffer), true);
    assert.equal(adapter.write(new Uint8Array(40 * 1024), () => { bigDone += 1; term.emitUserInput('x'); }), true);
    assert.equal(bigDone, 1);
    assert.deepEqual(inputs, ['x'], 'onDone user input must still route to onUserInput after sync write');
    assert.deepEqual(term.writes.map((c) => c.byteLength), [2, 2, 16384, 16384, 8192]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3750, D5): hiding the Terminal tab paused write draining and left callbacks
// in flight, piling up incoming PTY bytes behind a false 256 KiB backpressure stall when switching tabs.
test('hidden visibility settles in-flight writes without stalling or tripping false backpressure; manual pause stays paused', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];

    // Start an async chunk while visible, then hide before its rAF callback runs.
    let inFlightDone = 0;
    assert.equal(adapter.write(new Uint8Array(16 * 1024), () => { inFlightDone += 1; }), true);
    assert.equal(term.writeCallbacks.length, 1);
    const staleCb = term.writeCallbacks.shift();

    env.setVisibility('hidden');
    assert.equal(inFlightDone, 1, 'in-flight chunk settles when tab hides so draining never blocks on throttled callbacks');

    // Stream 320 KiB (above 256 KiB high-water) across 20 chunks while hidden; no stall and no false backpressure.
    let hiddenDone = 0;
    for (let i = 0; i < 20; i += 1) {
      assert.equal(adapter.write(new Uint8Array(16 * 1024), () => { hiddenDone += 1; }), true);
    }
    assert.equal(term.writes.length, 21, 'all hidden-tab chunks drain immediately');
    assert.equal(term.writeCallbacks.length, 0, 'hidden-tab writes must not register throttled callbacks');
    assert.equal(hiddenDone, 20);
    assert.deepEqual(bp, [], 'hidden-tab streaming must not trip a false 256 KiB backpressure pause');

    // Late rAF callback from before hiding is ignored (no double-ack or error).
    staleCb();
    assert.equal(inFlightDone, 1);

    // Manual pause still pauses both rAF and write draining even after visibility returns.
    adapter.pause();
    adapter.write(new Uint8Array(32 * 1024));
    assert.equal(term.writes.length, 21, 'manual pause queues writes');
    env.setVisibility('visible');
    assert.equal(term.writes.length, 21);

    adapter.resume();
    assert.equal(term.writes.length, 23);
    assert.equal(term.writes[21].byteLength, 16384);
    assert.equal(term.writes[22].byteLength, 16384);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: terminal-generated DA/CPR/DSR replies fired via onData refresh the 15m pp_term user-activity timer.
test('routes terminal replies to onTermReply and keeps keyboard and paste input on onUserInput', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const inputs = [];
    const replies = [];
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));

    // 1. Synchronous onData fired during term.write() goes to onTermReply even for non-CSI text.
    term.writeReply = `${ESC}[?62;1;2;6;22c`;
    adapter.write(`${ESC}[c`);
    term.writeReply = null;
    term.writeCallbacks.shift()();
    assert.deepEqual(replies, [`${ESC}[?62;1;2;6;22c`]);
    assert.deepEqual(inputs, []);

    // 2. Direct onData DA1/DA2/CPR/DSR replies go to onTermReply only.
    for (const seq of [`${ESC}[?1;2c`, `${ESC}[>0;0;0c`, `${ESC}[1;1R`, `${ESC}[0n`, `${ESC}[3n`, `${ESC}[1;1R${ESC}[?1;2c`]) {
      term.emitData(seq);
    }
    assert.equal(replies.length, 7);
    assert.deepEqual(inputs, []);

    // 3. Genuine keyboard input, bracketed paste, and unbracketed paste stay on onUserInput.
    term.emitUserInput('a');
    term.emitUserInput('\r');
    term.emitUserInput(`${ESC}[A`);
    term.emitUserInput(`${ESC}[200~${ESC}[1;1R${ESC}[201~`);
    term.paste(`${ESC}[1;1R`);
    assert.equal(adapter.paste(`${ESC}[1;1R`), true);
    assert.deepEqual(inputs, ['a', '\r', `${ESC}[A`, `${ESC}[200~${ESC}[1;1R${ESC}[201~`, `${ESC}[1;1R`, `${ESC}[1;1R`]);
    assert.equal(replies.length, 7);
    adapter.dispose();
    assert.equal(adapter.paste('after dispose'), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches: bare focus() scrolls mobile viewports or dispose() leaves stale listeners and queued writes.
test('focus uses DASH_FOCUS.focusQuiet and dispose tears down idempotently', async () => {
  const env = makeEnv({ visibility: 'hidden' });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];

    adapter.focus();
    adapter.focusQuiet();
    assert.equal(term.bareFocusCalls, 0);
    assert.equal(env.focusCalls.length, 2);
    assert.equal(env.focusCalls[0].kind, 'quiet');
    assert.equal(env.focusCalls[0].el, term.textarea);
    assert.equal(env.focusCalls[1].kind, 'quiet');
    assert.equal(env.focusCalls[1].el, term.textarea);

    let staleDone = 0;
    adapter.pause();
    adapter.write(new Uint8Array(16 * 1024), () => { staleDone += 1; });
    adapter.dispose();
    adapter.dispose(); // idempotent

    env.setVisibility('visible');
    env.host.dispatchEvent(new env.window.MouseEvent('mousedown', { bubbles: true, button: 0, clientX: 0, clientY: 0 }));
    env.doc.dispatchEvent(new env.window.MouseEvent('mousemove', { bubbles: true, clientX: 20, clientY: 0 }));
    env.doc.dispatchEvent(new env.window.MouseEvent('mouseup', { bubbles: true, button: 0, clientX: 20, clientY: 0 }));
    assert.equal(term.disposed, true);
    assert.equal(term.dataSubDisposed, true);
    assert.equal(env.fits[0].disposed, true);
    assert.equal(env.webLinks[0].disposed, true);
    assert.equal(staleDone, 0);
    assert.equal(adapter.write(new Uint8Array(8)), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): OSC 52 drops wrapped base64 (\r/\n) or empty clipboard clears, leaks clipboard
// via '?' read queries, accepts oversized/non-clipboard/invalid payloads, or crashes when clipboard is denied.
test('OSC 52 allows wrapped base64 and empty clears while rejecting read queries and invalid payloads', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const inputs = [];
    const replies = [];
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));
    const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');

    const send = (data) => assert.equal(term.triggerOsc(52, data), true);
    const sendFlush = async (data) => {
      send(data);
      await Promise.resolve();
    };
    env.fireTimers();
    const accesses = env.getClipboardAccesses();
    await sendFlush('c;?');
    await sendFlush(';?');
    assert.equal(env.getClipboardAccesses(), accesses, 'queries must not access navigator.clipboard');

    const utf8Text = 'café “quote”';
    const wrapped = b64('hello wrapped world').match(/.{1,8}/g).join('\r\n');
    const big = 'A'.repeat(env.CT.MAX_OSC52_BYTES);
    await sendFlush('c;' + b64('hello'));
    await sendFlush('c;' + wrapped);
    await sendFlush('c;');
    await sendFlush(';' + b64('from-tmux'));
    await sendFlush('pc;' + b64('both'));
    await sendFlush('c;' + b64(utf8Text));
    await sendFlush('c;' + b64(big));

    for (const sel of ['p', 's', '0', 'c8', 'cx']) await sendFlush(sel + ';' + b64('invalid selection'));
    await sendFlush('c');
    await sendFlush('c;not!base64');
    await sendFlush('c;abc');
    await sendFlush('c;' + Buffer.from([0xff, 0xfe]).toString('base64'));
    await sendFlush('c;' + b64(big + 'B'));

    assert.deepEqual(env.clipboardWrites, ['hello', 'hello wrapped world', '', 'from-tmux', 'both', utf8Text, big]);
    assert.equal(env.getClipboardReads(), 0, 'OSC 52 query must never read navigator.clipboard');
    assert.deepEqual(inputs, [], 'OSC 52 must never emit user input');
    assert.deepEqual(replies, [], 'OSC 52 query must never reply to the PTY');

    env.setClipboard(undefined);
    await sendFlush('c;' + b64('no-clip'));
    env.setClipboard({ writeText: () => Promise.reject(new Error('denied')) });
    await sendFlush('c;' + b64('denied'));
    await new Promise((r) => setImmediate(r));
    adapter.dispose();
    assert.equal(term.triggerOsc(52, 'c;'), undefined, 'disposed terminal must release its OSC handler');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754): setTheme/setFontSize/remeasureFont fail to update xterm.options or clamp cols
// to .gcanvas inner content width on mobile viewports.
test('setTheme, setFontSize, remeasureFont, and fitAdapter col clamping work cleanly', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const dark = { background: '#0b0e14', foreground: '#e6ebf4' };
    const light = { background: '#fbfcfe', foreground: '#171c26' };
    await adapter.mount(env.host, { terminalOptions: { theme: dark, fontSize: 12 } });
    const term = env.terms[0];

    assert.equal(adapter.setTheme(light), true);
    assert.deepEqual(plain(term.options.theme), light);
    assert.equal(adapter.setTheme(null), false);

    assert.equal(adapter.setFontSize(12), false, 'unchanged fontSize must be a no-op');
    assert.equal(adapter.setFontSize(0), false, 'non-positive fontSize must be rejected');
    assert.equal(adapter.setFontSize(NaN), false, 'non-finite fontSize must be rejected');
    assert.equal(adapter.setFontSize(15), true);
    assert.equal(term.options.fontSize, 15);

    assert.equal(adapter.remeasureFont(), true);
    assert.equal(term._core._charSizeService.measureCalls, 1);
    assert.equal(term._core._renderService.handleCharSizeChangedCalls, 1);

    let clientW = 0;
    let clientH = 0;
    let padLeft = '12px';
    let padRight = '12px';
    let displayVal = 'block';
    Object.defineProperty(env.host, 'clientWidth', { configurable: true, get: () => clientW });
    Object.defineProperty(env.host, 'clientHeight', { configurable: true, get: () => clientH });
    env.window.getComputedStyle = () => ({
      getPropertyValue(name) {
        if (name === 'padding-left') return padLeft;
        if (name === 'padding-right') return padRight;
        if (name === 'display') return displayVal;
        return '';
      },
    });
    // Bug it catches (#3779 slice 1): hidden or 0x0 containers fell through to FitAddon's 2x1 resize.
    env.fits[0].proposeDimensions = () => ({ cols: 2, rows: 1 });
    assert.equal(adapter.fit(), null, '0x0 container must no-op instead of resizing to 2x1');
    assert.equal(term.resizes.length, 0);

    // Hidden attribute, hidden ancestor, display:none, and 0x0 viewport also no-op even with positive size.
    clientW = 390;
    clientH = 240;
    env.host.hidden = true;
    assert.equal(adapter.fit(), null, 'hidden container must no-op');
    env.host.hidden = false;
    const wrap = env.window.document.createElement('div');
    wrap.hidden = true;
    env.host.parentNode.replaceChild(wrap, env.host);
    wrap.appendChild(env.host);
    assert.equal(adapter.fit(), null, 'container inside [hidden] ancestor must no-op');
    wrap.hidden = false;
    displayVal = 'none';
    assert.equal(adapter.fit(), null, 'display:none container must no-op');
    displayVal = 'block';
    const origW = env.window.innerWidth;
    const origH = env.window.innerHeight;
    Object.defineProperty(env.window, 'innerWidth', { configurable: true, value: 0 });
    assert.equal(adapter.fit(), null, 'zero-width viewport must no-op');
    Object.defineProperty(env.window, 'innerWidth', { configurable: true, value: origW });
    Object.defineProperty(env.window, 'innerHeight', { configurable: true, value: 0 });
    assert.equal(adapter.fit(), null, 'zero-height viewport must no-op');
    Object.defineProperty(env.window, 'innerHeight', { configurable: true, value: origH });
    assert.equal(term.resizes.length, 0);

    // Mobile container (390px wide, 12px padding each side -> inner 366px, safe 365px, cellWidth 8 -> max 45 cols).
    env.fits[0].proposeDimensions = () => ({ cols: 48, rows: 24 });
    clientW = 390;
    clientH = 0;
    assert.deepEqual(plain(adapter.fit()), { cols: 45, rows: 24 });
    assert.ok(45 * 8 <= 366 - 1, 'clamped canvas CSS width must stay strictly inside inner content width');

    // Fractional padding (12.5px each -> inner 365px, safe 364px, cellWidth 8 -> max 45 cols).
    padLeft = '12.5px';
    padRight = '12.5px';
    assert.deepEqual(plain(adapter.fit()), { cols: 45, rows: 24 });

    // Normal fit already inside safe margin (40 * 8 = 320 <= 364) is not shrunk further.
    env.fits[0].proposeDimensions = () => ({ cols: 40, rows: 24 });
    assert.deepEqual(plain(adapter.fit()), { cols: 40, rows: 24 });

    // Tiny laid-out container where inner width <= 0 clamps to MIN_COLS (2).
    clientW = 10;
    env.fits[0].proposeDimensions = () => ({ cols: 20, rows: 24 });
    assert.deepEqual(plain(adapter.fit()), { cols: 2, rows: 24 });

    adapter.dispose();
    assert.equal(adapter.setTheme(dark), false);
    assert.equal(adapter.setFontSize(12), false);
    assert.equal(adapter.remeasureFont(), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3754, #3753): vendored xterm.js UMD scripts fail to mount through CT_TERM,
// drop onTitleChange on Uint8Array writes, misroute async DECRQM/OSC 11 replies to onUserInput instead of
// onTermReply, break bracketed paste encoding and input routing, default cursorBlink off, or rewrite
// explicit truecolor cell RGB values on setTheme() like the removed remapCell() helper.
test('real vendored xterm.js UMD scripts mount, fire onTitleChange, separate async replies from input, and bracket pastes', async () => {
  const env = makeRealXtermEnv({ scripts: [PROGRAM_STATUS_JS] });
  const { window, rafs } = env;
  try {
    let mountedTerm = null;
    class SpyTerminal extends window.Terminal {
      constructor(options) {
        super(options);
        mountedTerm = this;
      }
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document, Terminal: SpyTerminal });
    const titles = [];
    const inputs = [];
    const replies = [];
    const statuses = [];
    adapter.onTitleChange((t) => titles.push(t));
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));
    adapter.onProgramStatusChange((s) => statuses.push(plain(s)));
    const dims = await adapter.mount(window.document.getElementById('host'), {
      cols: 80,
      rows: 24,
      terminalOptions: { theme: { background: '#0b0e14', foreground: '#e6ebf4' } },
    });
    assert.deepEqual(plain(dims), { cols: 80, rows: 24 });
    assert.ok(window.document.querySelector('#host .xterm'), 'xterm root element must mount');
    assert.equal(mountedTerm.options.cursorBlink, true, 'real xterm.js must mount with cursorBlink enabled by default');
    assert.equal(mountedTerm.options.allowProposedApi, true, 'Unicode11Addon requires allowProposedApi on xterm.js 6.0.0');
    assert.equal(mountedTerm.unicode.activeVersion, '11', 'real xterm.js must activate Unicode 11');

    const enc = new TextEncoder();
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}]2;xterm-title-ok\x07`), resolve);
    });
    assert.deepEqual(titles, ['xterm-title-ok']);

    // Verify Unicode 11 width rules are active: U+1F973 (partying face, added in Unicode 11.0) takes 2 cells.
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}[H\u{1F973}Z`), resolve);
    });
    const emojiLine = mountedTerm.buffer.active.getLine(0);
    assert.equal(emojiLine.getCell(0).getChars(), '\u{1F973}');
    assert.equal(emojiLine.getCell(0).getWidth(), 2, 'Unicode 11 emoji must occupy 2 cells');
    assert.equal(emojiLine.getCell(2).getChars(), 'Z', 'text after Unicode 11 emoji must start at column 2');

    // Verify ProgramStatusAddon parses OSC 7501 reports and routes '?' replies to onTermReply, not onUserInput.
    const psTitle = Buffer.from('Running build').toString('base64');
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}]7501;state=working:progress=42:title=${psTitle}${ESC}\\`), resolve);
    });
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}]7501;state=clear${ESC}\\`), resolve);
    });
    assert.deepEqual(statuses, [
      { state: 'working', progress: 42, label: 'Running build' },
      null,
    ]);
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}]7501;?\x07`), resolve);
    });
    assert.equal(replies.length, 1, 'OSC 7501 query reply must route to onTermReply');
    assert.equal(replies[0], `${ESC}]7501;?${ESC}\\`);
    assert.deepEqual(inputs, [], 'OSC 7501 query reply must never leak into onUserInput');

    // DECRQM and OSC 11 queries run inside xterm's async setTimeout write buffer, so inWrite is false
    // when xterm emits the replies; they must still route to onTermReply and never onUserInput.
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}[?2004$p${ESC}]11;?\x07`), resolve);
    });
    assert.equal(replies.length, 3, 'DECRQM and OSC 11 replies must both route to onTermReply');
    assert.match(replies[1], /^\u001b\[\?2004;[0-4]\$y$/);
    assert.match(replies[2], /^\u001b\]11;rgb:[0-9a-f]+\/[0-9a-f]+\/[0-9a-f]+\u001b\\$/i);
    assert.deepEqual(inputs, [], 'async terminal replies must never leak into onUserInput');

    // Enable bracketed paste mode and verify paste wraps text, normalizes LF to CR, and stays on onUserInput.
    await new Promise((resolve) => {
      adapter.write(enc.encode(`${ESC}[?2004h`), resolve);
    });
    assert.equal(adapter.paste('line1\nline2'), true);
    assert.equal(adapter.paste(`${ESC}[?1;2c`), true);
    assert.deepEqual(inputs, [
      `${ESC}[200~line1\rline2${ESC}[201~`,
      `${ESC}[200~${ESC}[?1;2c${ESC}[201~`,
    ]);
    assert.equal(replies.length, 3, 'pasted text (including reply-like sequences) must never route to onTermReply');

    // Explicit 24-bit RGB cells matching the initial theme's fg/bg must not be rewritten on setTheme().
    await new Promise((resolve) => {
      adapter.write(
        enc.encode(`${ESC}[H${ESC}[38;2;230;235;244;48;2;11;14;20mX${ESC}[38;2;11;14;20;48;2;230;235;244mY${ESC}[0m`),
        resolve,
      );
    });
    const light = { background: '#fbfcfe', foreground: '#171c26' };
    assert.equal(adapter.setTheme(light), true);
    assert.deepEqual(plain(mountedTerm.options.theme), light);
    const line = mountedTerm.buffer.active.getLine(0);
    const cellX = line.getCell(0);
    const cellY = line.getCell(1);
    assert.equal(cellX.getChars(), 'X');
    assert.equal(cellX.isFgRGB(), true);
    assert.equal(cellX.getFgColor(), 0xe6ebf4);
    assert.equal(cellX.isBgRGB(), true);
    assert.equal(cellX.getBgColor(), 0x0b0e14);
    assert.equal(cellY.getChars(), 'Y');
    assert.equal(cellY.isFgRGB(), true);
    assert.equal(cellY.getFgColor(), 0x0b0e14);
    assert.equal(cellY.isBgRGB(), true);
    assert.equal(cellY.getBgColor(), 0xe6ebf4);

    adapter.dispose();
    assert.equal(rafs.size, 0, 'dispose must leave no pending requestAnimationFrame callbacks');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (follow-up to #3754): real vendored FitAddon reads .gcanvas border-box height and
// subtracts only .xterm's zero padding, so fitAdapter proposed 35 rows for a 600px container with 8px
// desktop padding (10px on phones) and 17px cells, clipping the bottom row past the clip edge.
test('real vendored FitAddon fit() clamps rows inside .gcanvas padding on desktop and phone viewports', async () => {
  const env = makeRealXtermEnv({ hostClass: 'gcanvas', scripts: [TERMINAL_UI_SRC] });
  const { window } = env;
  try {
    const host = window.document.getElementById('host');
    let clientW = 800;
    let clientH = 600;
    let padTop = 8;
    let padBottom = 8;
    let padLeft = 10;
    let padRight = 10;
    Object.defineProperty(host, 'clientWidth', { configurable: true, get: () => clientW });
    Object.defineProperty(host, 'clientHeight', { configurable: true, get: () => clientH });
    window.getComputedStyle = (el) => ({
      getPropertyValue(name) {
        if (el === host) {
          if (name === 'width') return `${clientW}px`;
          if (name === 'height') return `${clientH}px`;
          if (name === 'padding-top') return `${padTop}px`;
          if (name === 'padding-bottom') return `${padBottom}px`;
          if (name === 'padding-left') return `${padLeft}px`;
          if (name === 'padding-right') return `${padRight}px`;
          return '';
        }
        if (name.startsWith('padding-')) return '0px';
        return '';
      },
    });

    const RealFitAddon = window.FitAddon.FitAddon;
    let mountedTerm = null;
    let lastProposed = null;
    class SpyFitAddon extends RealFitAddon {
      activate(term) {
        mountedTerm = term;
        super.activate(term);
      }
      proposeDimensions() {
        lastProposed = super.proposeDimensions();
        return lastProposed;
      }
    }

    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document, FitAddon: SpyFitAddon });
    await adapter.mount(host, {
      cols: 80,
      rows: 24,
      terminalOptions: { theme: { background: '#fbfcfe', foreground: '#171c26' } },
    });
    const dimsObj = mountedTerm._core._renderService.dimensions;
    const origCss = dimsObj.css;
    Object.defineProperty(dimsObj, 'css', {
      configurable: true,
      get: () => ({ ...origCss, cell: { width: 8, height: 17 } }),
      set() {},
    });

    // Issue proof input: desktop .gcanvas border-box height 600px, padding 8px 10px, cell 8x17.
    const desktopDims = plain(adapter.fit());
    assert.equal(lastProposed.rows, 35, 'vendored FitAddon proposes floor(600/17)=35 from border-box height');
    assert.equal(desktopDims.rows, 34);
    assert.ok(padTop + desktopDims.rows * 17 <= clientH - padBottom, 'desktop rows must stay inside padding');

    // Phone padding (10px 12px) at 597px height: addon proposes 35, desktop fits 34, phone fits 33.
    clientH = 597;
    assert.equal(plain(adapter.fit()).rows, 34);
    padTop = 10;
    padBottom = 10;
    padLeft = 12;
    padRight = 12;
    const phoneDims = plain(adapter.fit());
    assert.equal(lastProposed.rows, 35);
    assert.equal(phoneDims.rows, 33);
    assert.ok(padTop + phoneDims.rows * 17 <= clientH - padBottom, 'phone rows must stay inside padding');

    // Unlaid-out container (clientHeight === 0) leaves proposed rows unchanged.
    const origPropose = SpyFitAddon.prototype.proposeDimensions;
    clientH = 0;
    SpyFitAddon.prototype.proposeDimensions = function () { return { cols: 40, rows: 24 }; };
    try {
      assert.deepEqual(plain(adapter.fit()), { cols: 40, rows: 24 });
    } finally {
      SpyFitAddon.prototype.proposeDimensions = origPropose;
    }

    // Tiny laid-out container (34px tall with 10px top/bottom padding -> 14px inner < 17px cell)
    // causes FitAddon to propose 2 rows, which clamps to MIN_ROWS (1).
    clientH = 34;
    const tinyDims = plain(adapter.fit());
    assert.equal(lastProposed.rows, 2);
    assert.equal(tinyDims.rows, 1);

    // Negative inner height (clientHeight smaller than vertical padding) also clamps to MIN_ROWS (1).
    clientH = 10;
    SpyFitAddon.prototype.proposeDimensions = function () { return { cols: 40, rows: 5 }; };
    try {
      assert.equal(plain(adapter.fit()).rows, 1);
    } finally {
      SpyFitAddon.prototype.proposeDimensions = origPropose;
    }

    // Already-fitting proposed rows are not shrunk further.
    clientH = 600;
    padTop = 8;
    padBottom = 8;
    padLeft = 10;
    padRight = 10;
    SpyFitAddon.prototype.proposeDimensions = function () { return { cols: 40, rows: 20 }; };
    try {
      assert.deepEqual(plain(adapter.fit()), { cols: 40, rows: 20 });
    } finally {
      SpyFitAddon.prototype.proposeDimensions = origPropose;
    }

    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3930): CT_TERM left term.textarea enabled and editable in inputMode="none",
// so mobile WebKit raised the soft keyboard on screen taps or focusQuiet(); also catches broken
// mode restoration, paste(), or mouse reporting while locked.
test('CT_TERM locks textarea in none mode, suppresses focusQuiet while keeping paste and mouse reporting, and restores modes', async () => {
  const env = makeRealXtermEnv();
  const { window } = env;
  const focusCalls = [];
  window.DASH_FOCUS = {
    focusQuiet(el) { focusCalls.push(el); el.focus(); },
  };
  try {
    let realTerm = null;
    const RealTerminal = window.Terminal;
    class CapturingTerminal extends RealTerminal {
      constructor(opts) { super(opts); realTerm = this; }
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document, Terminal: CapturingTerminal });
    await adapter.mount(window.document.getElementById('host'), {
      cols: 80,
      rows: 24,
      inputMode: 'none',
    });
    const ta = window.document.querySelector('#host .xterm-helper-textarea');
    const screen = window.document.querySelector('#host .xterm-screen');
    assert.ok(ta && screen, 'expected xterm textarea and screen');
    assert.equal(ta.inputMode, 'none');
    assert.equal(ta.getAttribute('inputmode'), 'none');
    assert.equal(ta.getAttribute('autocomplete'), 'off');
    assert.equal(ta.getAttribute('autocorrect'), 'off');
    assert.equal(ta.getAttribute('autocapitalize'), 'off');
    assert.equal(ta.getAttribute('spellcheck'), 'false');
    assert.equal(ta.getAttribute('data-1p-ignore'), 'true');
    assert.equal(ta.getAttribute('data-lpignore'), 'true');
    assert.equal(ta.getAttribute('data-bwignore'), 'true');
    assert.equal(ta.getAttribute('data-form-type'), 'other');
    assert.equal(ta.getAttribute('name'), null);
    assert.equal(ta.getAttribute('id'), null);
    assert.equal(ta.readOnly, true);
    assert.equal(ta.disabled, true);

    // focus() and focusQuiet() are suppressed while inputMode === 'none'.
    adapter.focus();
    adapter.focusQuiet();
    assert.equal(focusCalls.length, 0);
    assert.notEqual(window.document.activeElement, ta);

    // Screen taps keep the textarea locked and unfocused while SGR mouse reporting still emits input.
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await new Promise((resolve) => {
      adapter.write(`${ESC}[?1000h${ESC}[?1006h`, resolve);
    });
    setMouseMetrics(realTerm);
    screen.dispatchEvent(new window.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0, buttons: 1, clientX: 8, clientY: 16 }));
    screen.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 0, buttons: 0, clientX: 8, clientY: 16 }));
    assert.notEqual(window.document.activeElement, ta);
    assert.equal(ta.inputMode, 'none');
    assert.equal(ta.getAttribute('inputmode'), 'none');
    assert.equal(ta.readOnly, true);
    assert.equal(ta.disabled, true);
    assert.ok(inputs.some((d) => d.startsWith(`${ESC}[<0;`) && d.endsWith('M')), `expected SGR mouse press, got ${JSON.stringify(inputs)}`);
    assert.ok(inputs.some((d) => d.startsWith(`${ESC}[<0;`) && d.endsWith('m')), `expected SGR mouse release, got ${JSON.stringify(inputs)}`);

    // paste() still emits user input while locked.
    assert.equal(adapter.paste('hello'), true);
    assert.ok(inputs.includes('hello'), `expected pasted text, got ${JSON.stringify(inputs)}`);

    // Switching to 'text' unlocks textarea, updates attribute, and restores focusQuiet().
    assert.equal(adapter.setInputMode('text'), true);
    assert.equal(adapter.setInputMode('text'), false);
    assert.equal(ta.inputMode, 'text');
    assert.equal(ta.getAttribute('inputmode'), 'text');
    assert.equal(ta.readOnly, false);
    assert.equal(ta.disabled, false);
    adapter.focusQuiet();
    assert.equal(focusCalls.length, 1);
    assert.equal(window.document.activeElement, ta);

    // Invalid modes are rejected without altering current mode or lock flags.
    assert.equal(adapter.setInputMode('numeric'), false);
    assert.equal(ta.getAttribute('inputmode'), 'text');
    assert.equal(ta.readOnly, false);
    assert.equal(ta.disabled, false);

    // Switching from focused 'text' to 'none' locks all three guards and blurs the active textarea.
    let blurs = 0;
    const origBlur = ta.blur.bind(ta);
    ta.blur = () => { blurs += 1; origBlur(); };
    let blurState = null;
    adapter.onBlur(() => {
      blurState = { disabled: ta.disabled, readOnly: ta.readOnly, inputmode: ta.getAttribute('inputmode') };
    });
    assert.equal(adapter.setInputMode('none'), true);
    assert.equal(ta.inputMode, 'none');
    assert.equal(ta.getAttribute('inputmode'), 'none');
    assert.equal(ta.readOnly, true);
    assert.equal(ta.disabled, true);
    assert.equal(blurs, 1);
    assert.notEqual(window.document.activeElement, ta);
    assert.deepEqual(blurState, { disabled: true, readOnly: true, inputmode: 'none' });

    // Switching to '' unlocks textarea and removes the inputmode attribute.
    assert.equal(adapter.setInputMode(''), true);
    assert.equal(ta.inputMode, '');
    assert.equal(ta.getAttribute('inputmode'), null);
    assert.equal(ta.readOnly, false);
    assert.equal(ta.disabled, false);
    assert.equal(adapter.setInputMode(''), false);

    // blur() blurs only when the terminal textarea is activeElement.
    const other = window.document.createElement('button');
    window.document.body.appendChild(other);
    other.focus();
    assert.equal(window.document.activeElement, other);
    assert.equal(adapter.blur(), false);
    assert.equal(blurs, 1);
    ta.focus();
    assert.equal(adapter.blur(), true);
    assert.equal(blurs, 2);

    adapter.dispose();
    assert.equal(adapter.setInputMode('none'), false);
    assert.equal(adapter.blur(), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3930): adapter.onBlur failed to validate callbacks, notify on textarea blur,
// unsubscribe cleanly, or remove its tracked DOM listener on dispose(); also confirms touch scroll
// and long-press selection keep working while inputMode === 'none'.
test('onBlur lifecycle cleans up on unsubscribe/dispose and touch scroll/selection work while locked', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    assert.throws(() => adapter.onBlur('not-a-fn'), { name: 'TypeError', message: /listener must be a function/ });

    let preMountBlurs = 0;
    const unsubPre = adapter.onBlur(() => { preMountBlurs += 1; });
    await adapter.mount(env.host, { inputMode: 'none' });
    const term = env.terms[0];
    const ta = term.textarea;
    assert.equal(ta.disabled, true);
    assert.equal(ta.readOnly, true);
    assert.equal(ta.getAttribute('inputmode'), 'none');

    let removedBlur = 0;
    const origRemove = ta.removeEventListener.bind(ta);
    ta.removeEventListener = (type, fn, opts) => {
      if (type === 'blur') removedBlur += 1;
      return origRemove(type, fn, opts);
    };

    let activeBlurs = 0;
    adapter.onBlur(() => { activeBlurs += 1; });
    ta.dispatchEvent(new env.window.FocusEvent('blur'));
    assert.equal(preMountBlurs, 1);
    assert.equal(activeBlurs, 1);

    unsubPre();
    ta.dispatchEvent(new env.window.FocusEvent('blur'));
    assert.equal(preMountBlurs, 1);
    assert.equal(activeBlurs, 2);

    // Touch scroll (scrollback + mouse wheel reporting) and long-press selection still work while locked.
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    dispatchTouch(env, term, 'touchstart', 26, 52);
    dispatchTouch(env, term, 'touchmove', 26, 20);
    dispatchTouch(env, term, 'touchend', 26, 20);
    assert.ok(term.scrollLinesCalls.length > 0, 'expected touch scrollback while locked');

    term.modes.mouseTrackingMode = 'vt200';
    dispatchTouch(env, term, 'touchstart', 26, 52);
    dispatchTouch(env, term, 'touchmove', 26, 20);
    dispatchTouch(env, term, 'touchend', 26, 20);
    assert.ok(inputs.some((d) => d.startsWith(`${ESC}[Ma`)), `expected legacy mouse wheel report while locked, got ${JSON.stringify(inputs)}`);
    inputs.length = 0;
    term.triggerCsi('?', 'h', [1006]);
    dispatchTouch(env, term, 'touchstart', 26, 52);
    dispatchTouch(env, term, 'touchmove', 26, 20);
    dispatchTouch(env, term, 'touchend', 26, 20);
    assert.ok(inputs.some((d) => d.startsWith(`${ESC}[<65;`)), `expected SGR mouse wheel report with DECSET 1006 while locked, got ${JSON.stringify(inputs)}`);

    dispatchTouch(env, term, 'touchstart', 26, 52);
    env.fireTimers();
    assert.equal(term.selections.length, 1);
    dispatchTouch(env, term, 'touchend', 26, 52);

    // dispose() removes the tracked DOM blur listener and ignores later registrations and events.
    adapter.dispose();
    assert.equal(removedBlur, 1);
    let postDisposeBlurs = 0;
    adapter.onBlur(() => { postDisposeBlurs += 1; });
    ta.dispatchEvent(new env.window.FocusEvent('blur'));
    assert.equal(activeBlurs, 2);
    assert.equal(postDisposeBlurs, 0);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3841): WebglAddon was not loaded on mount when available, or adapter.dispose()
// failed to dispose WebglAddon and its onContextLoss subscription once before term.dispose().
test('WebglAddon loads when available and dispose() cleans up addon and onContextLoss listener once before term.dispose()', async () => {
  const env = makeEnv();
  try {
    const events = [];
    const webgls = [];
    class FakeWebglAddon {
      constructor() {
        this.activated = false;
        this.disposeCalls = 0;
        this.subDisposed = 0;
        this.lossListeners = new Set();
        webgls.push(this);
      }
      onContextLoss(cb) {
        this.lossListeners.add(cb);
        return { dispose: () => { this.subDisposed += 1; this.lossListeners.delete(cb); } };
      }
      activate(t) {
        this.activated = Boolean(t);
        events.push('webgl-activate');
      }
      dispose() {
        this.disposeCalls += 1;
        events.push('webgl-dispose');
      }
    }
    const adapter = env.makeAdapter({ WebglAddon: FakeWebglAddon });
    await adapter.mount(env.host);
    const term = env.terms[0];
    const origTermDispose = term.dispose.bind(term);
    term.dispose = () => { events.push('term-dispose'); origTermDispose(); };

    assert.equal(webgls.length, 1);
    assert.equal(webgls[0].activated, true);
    assert.equal(webgls[0].lossListeners.size, 1);
    assert.equal(term.addons.includes(webgls[0]), true);

    adapter.dispose();
    adapter.dispose();
    assert.equal(webgls[0].subDisposed, 1);
    assert.equal(webgls[0].disposeCalls, 1);
    assert.equal(webgls[0].lossListeners.size, 0);
    assert.equal(term.disposed, true);
    assert.deepEqual(events, ['webgl-activate', 'webgl-dispose', 'term-dispose']);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3841): a throw from new WebglAddon() or loadAddon() aborted mountAdapter(),
// leaked the onContextLoss subscription, or retried WebGL instead of falling back permanently to DOM.
test('WebglAddon constructor and loadAddon throws fall back cleanly to DOM without retrying or leaking listeners', async () => {
  const env = makeEnv();
  try {
    let ctorCalls = 0;
    class ThrowingCtorWebglAddon {
      constructor() {
        ctorCalls += 1;
        throw new Error('webgl2 unsupported');
      }
    }
    const adapter1 = env.makeAdapter({ WebglAddon: ThrowingCtorWebglAddon });
    const dims1 = await adapter1.mount(env.host);
    assert.deepEqual(plain(dims1), { cols: 80, rows: 24 });
    assert.equal(ctorCalls, 1);
    assert.equal(env.terms[0].opened, true);
    assert.equal(env.fits[0].activated, true);
    assert.equal(env.webLinks[0].activated, true);
    assert.equal(env.unicode11s[0].activated, true);
    assert.equal(env.programStatuses[0].activated, true);
    assert.equal(env.searches[0].activated, true);
    assert.equal(env.terms[0].addons.length, 5);
    adapter1.dispose();
    assert.equal(ctorCalls, 1);

    const activateFailed = [];
    class ThrowingActivateWebglAddon {
      constructor() {
        this.disposeCalls = 0;
        this.subDisposed = 0;
        this.lossListeners = new Set();
        activateFailed.push(this);
      }
      onContextLoss(cb) {
        this.lossListeners.add(cb);
        return { dispose: () => { this.subDisposed += 1; this.lossListeners.delete(cb); } };
      }
      activate() { throw new Error('WebGL2 context creation failed'); }
      dispose() { this.disposeCalls += 1; }
    }
    const adapter2 = env.makeAdapter({ WebglAddon: ThrowingActivateWebglAddon });
    const dims2 = await adapter2.mount(env.host);
    assert.deepEqual(plain(dims2), { cols: 80, rows: 24 });
    assert.equal(activateFailed.length, 1);
    assert.equal(activateFailed[0].subDisposed, 1);
    assert.equal(activateFailed[0].disposeCalls, 1);
    assert.equal(activateFailed[0].lossListeners.size, 0);
    assert.equal(env.terms[1].opened, true);
    adapter2.dispose();
    assert.equal(activateFailed[0].subDisposed, 1);
    assert.equal(activateFailed[0].disposeCalls, 1);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3841): onContextLoss did not dispose WebglAddon once, leaked its listener,
// or double-disposed when context loss fired again or adapter.dispose() ran afterward.
test('WebglAddon onContextLoss disposes addon and listener once and does not double-dispose on repeat loss or adapter.dispose()', async () => {
  const env = makeEnv();
  try {
    let fireLoss = null;
    const webgls = [];
    class LossWebglAddon {
      constructor() {
        this.disposeCalls = 0;
        this.subDisposed = 0;
        this.lossListeners = new Set();
        webgls.push(this);
      }
      onContextLoss(cb) {
        this.lossListeners.add(cb);
        fireLoss = cb;
        return { dispose: () => { this.subDisposed += 1; this.lossListeners.delete(cb); } };
      }
      activate() {}
      dispose() { this.disposeCalls += 1; }
    }
    const adapter = env.makeAdapter({ WebglAddon: LossWebglAddon });
    await adapter.mount(env.host);
    assert.equal(webgls.length, 1);
    assert.equal(webgls[0].disposeCalls, 0);

    fireLoss();
    assert.equal(webgls[0].subDisposed, 1);
    assert.equal(webgls[0].disposeCalls, 1);
    assert.equal(webgls[0].lossListeners.size, 0);

    // Repeat context-loss callback and later adapter.dispose() must not dispose WebglAddon again.
    fireLoss();
    adapter.dispose();
    assert.equal(webgls[0].subDisposed, 1);
    assert.equal(webgls[0].disposeCalls, 1);
    assert.equal(webgls.length, 1);
    assert.equal(env.terms[0].disposed, true);
  } finally {
    env.cleanup();
  }
});

function makeSpyWebglClass(instances, opts = {}) {
  return class SpyWebglAddon {
    constructor() {
      this.id = instances.length;
      this.activated = false;
      this.disposeCalls = 0;
      this.subDisposed = 0;
      this.lossListeners = new Set();
      this.fireLoss = null;
      instances.push(this);
      if (opts.shouldThrow && opts.shouldThrow(this.id)) throw new Error('webgl retry failed');
    }
    onContextLoss(cb) {
      this.lossListeners.add(cb);
      this.fireLoss = cb;
      return { dispose: () => { this.subDisposed += 1; this.lossListeners.delete(cb); } };
    }
    activate(t) {
      this.activated = Boolean(t);
      if (opts.throwOnActivate && opts.throwOnActivate(this.id)) throw new Error('webgl activate failed');
    }
    dispose() { this.disposeCalls += 1; }
  };
}

function fireByDelay(env, ms) {
  let count = 0;
  for (const [id, entry] of Array.from(env.timers.entries())) {
    if (entry.ms === ms) {
      env.timers.delete(id);
      entry.fn();
      count += 1;
    }
  }
  return count;
}

// Bug it catches (#4504): hidden desktop tabs kept WebGL contexts past 30 s, failed to cancel eviction
// on early reveal, or lost scrollback / failed to reattach WebGL when revealed or on visibilitychange.
test('hidden desktop tab disposes WebGL after 30 s, cancels on early reveal, and reattaches preserving terminal', async () => {
  const env = makeEnv();
  try {
    const webgls = [];
    const WebglAddon = makeSpyWebglClass(webgls);
    const adapter = env.makeAdapter({ WebglAddon });
    await adapter.mount(env.host);
    fireByDelay(env, 1000); // Drain OSC 52 attach suppression timer so remaining timers are WebGL only.
    const term = env.terms[0];
    adapter.write('keep scrollback');
    assert.equal(adapter.renderer, 'webgl');

    adapter.setVisible(false);
    assert.equal(webgls[0].disposeCalls, 0);
    assert.deepEqual([...env.timers.values()].map((t) => t.ms), [30_000]);

    // Revealing before 30 s cancels the idle timer and keeps the existing context alive.
    adapter.setVisible(true);
    assert.equal(env.timers.size, 0);
    assert.equal(webgls.length, 1);

    // Hiding for 30 s disposes WebGL without disposing the terminal or clearing scrollback.
    adapter.setVisible(false);
    assert.equal(fireByDelay(env, 30_000), 1);
    assert.equal(adapter.renderer, 'dom');
    assert.equal(webgls[0].disposeCalls, 1);
    assert.equal(webgls[0].subDisposed, 1);
    assert.equal(term.disposed, false);
    assert.equal(term.writes.length, 1);

    // Revealing reattaches a fresh WebGL addon on the same terminal instance.
    adapter.setVisible(true);
    assert.equal(adapter.renderer, 'webgl');
    assert.equal(webgls.length, 2);
    assert.equal(env.terms.length, 1);

    // Document visibilitychange hidden -> 30 s -> visible follows the same recycle cycle.
    env.setVisibility('hidden');
    assert.equal(fireByDelay(env, 30_000), 1);
    assert.equal(adapter.renderer, 'dom');
    assert.equal(webgls[1].disposeCalls, 1);
    env.setVisibility('visible');
    assert.equal(adapter.renderer, 'webgl');
    assert.equal(webgls.length, 3);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4504): opening more than 4 desktop tabs did not evict the least recently used hidden
// WebGL context first, or evicted a visible tab / stale recency order after a reveal.
test('LRU eviction releases the least recently used hidden WebGL context above 4 and spares visible tabs', async () => {
  const env = makeEnv();
  try {
    const webgls = [];
    const WebglAddon = makeSpyWebglClass(webgls);
    const tabs = [];
    for (let i = 0; i < 4; i += 1) {
      const a = env.makeAdapter({ WebglAddon });
      await a.mount(env.host);
      a.setVisible(false);
      tabs.push(a);
    }
    assert.equal(tabs.filter((a) => a.renderer === 'webgl').length, 4);

    // Refresh tab 0 then return to tab 3 so tab 1 becomes the least recently used hidden context.
    // Switching the browser tab hidden and visible within 30 s must not scramble hidden LRU order.
    tabs[0].setVisible(true);
    tabs[3].setVisible(true);
    tabs[0].setVisible(false);
    env.setVisibility('hidden');
    env.setVisibility('visible');

    const tab4 = env.makeAdapter({ WebglAddon });
    await tab4.mount(env.host);
    tabs.push(tab4);
    assert.equal(tabs[1].renderer, 'dom', 'oldest hidden tab 1 must be evicted first');
    assert.equal(tabs[0].renderer, 'webgl', 'recently revealed tab 0 must stay warm');
    assert.equal(tabs[2].renderer, 'webgl');
    assert.equal(tabs[3].renderer, 'webgl');
    assert.equal(tabs[4].renderer, 'webgl');

    // Revealing tab 1 reattaches it by evicting the next LRU hidden tab (tab 2), never visible tab 4.
    tabs[1].setVisible(true);
    assert.equal(tabs[1].renderer, 'webgl');
    assert.equal(tabs[2].renderer, 'dom');
    assert.equal(tabs[4].renderer, 'webgl');

    // Coarse-pointer (webgl: false) never constructs WebglAddon even when revealed.
    const coarse = env.makeAdapter({ WebglAddon });
    const beforeCount = webgls.length;
    await coarse.mount(env.host, { webgl: false });
    coarse.setVisible(false);
    coarse.setVisible(true);
    assert.equal(coarse.renderer, 'dom');
    assert.equal(webgls.length, beforeCount);

    for (const a of tabs) a.dispose();
    coarse.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4504): onContextLoss retried immediately or more than once, or failed to fall back
// permanently to DOM when the retry threw or the replacement context was lost.
test('onContextLoss retries once after 100 ms and latches DOM on retry throw or second loss', async () => {
  const env = makeEnv();
  try {
    // Case 1: retry succeeds after 100 ms, then a second loss latches DOM permanently.
    const webgls = [];
    const a1 = env.makeAdapter({ WebglAddon: makeSpyWebglClass(webgls) });
    await a1.mount(env.host);
    fireByDelay(env, 1000); // Drain OSC 52 attach suppression timer so remaining timers are WebGL only.
    webgls[0].fireLoss();
    assert.equal(a1.renderer, 'dom');
    assert.equal(webgls.length, 1);
    assert.deepEqual([...env.timers.values()].map((t) => t.ms), [100]);
    assert.equal(fireByDelay(env, 100), 1);
    assert.equal(a1.renderer, 'webgl');
    assert.equal(webgls.length, 2);

    webgls[1].fireLoss();
    assert.equal(a1.renderer, 'dom');
    assert.equal(env.timers.size, 0, 'second loss must not schedule another retry');
    a1.setVisible(false);
    a1.setVisible(true);
    assert.equal(a1.renderer, 'dom', 'latched DOM fallback must persist across reveal');
    assert.equal(webgls.length, 2);
    a1.dispose();

    // Case 2: retry constructor throws -> latched DOM fallback persists across reveal.
    const failWebgls = [];
    const a2 = env.makeAdapter({ WebglAddon: makeSpyWebglClass(failWebgls, { shouldThrow: (id) => id === 1 }) });
    await a2.mount(env.host);
    failWebgls[0].fireLoss();
    assert.equal(fireByDelay(env, 100), 1);
    assert.equal(a2.renderer, 'dom');
    assert.equal(failWebgls.length, 2);
    a2.setVisible(false);
    a2.setVisible(true);
    assert.equal(a2.renderer, 'dom');
    assert.equal(failWebgls.length, 2);
    a2.dispose();

    // Case 3: context loss while hidden does not attach until revealed, then spends the one retry.
    const hidWebgls = [];
    const a3 = env.makeAdapter({ WebglAddon: makeSpyWebglClass(hidWebgls) });
    await a3.mount(env.host);
    fireByDelay(env, 1000); // Drain OSC 52 attach suppression timer so remaining timers are WebGL only.
    a3.setVisible(false);
    hidWebgls[0].fireLoss();
    assert.equal(fireByDelay(env, 100), 1);
    assert.equal(a3.renderer, 'dom', 'must not attach WebGL while hidden');
    assert.equal(hidWebgls.length, 1);
    a3.setVisible(true);
    assert.equal(a3.renderer, 'webgl');
    assert.equal(hidWebgls.length, 2);
    hidWebgls[1].fireLoss();
    assert.equal(a3.renderer, 'dom');
    assert.equal(env.timers.size, 0);
    a3.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3841): real vendored addon-webgl.js global export shape changed or failed
// to fall back cleanly to the DOM renderer when WebGL2 is unavailable in the browser environment.
test('real vendored addon-webgl.js exports WebglAddon.WebglAddon and falls back cleanly to DOM when WebGL2 is unavailable', async () => {
  const env = makeRealXtermEnv({ scripts: [WEBGL_JS] });
  const { window } = env;
  try {
    assert.equal(typeof window.WebglAddon.WebglAddon, 'function');

    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document });
    const dims = await adapter.mount(window.document.getElementById('host'), { cols: 80, rows: 24 });
    assert.deepEqual(plain(dims), { cols: 80, rows: 24 });
    assert.ok(window.document.querySelector('#host .xterm'), 'DOM renderer must stay mounted after WebGL2 fallback');
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3843): CT_TERM fails to load Unicode11Addon, omits allowProposedApi required by xterm.js 6.0.0,
// leaves unicode.activeVersion on '6', crashes when the addon global is absent, or leaks the addon on error/dispose.
test('Unicode11Addon loads once, activates version 11, skips safely when absent, and disposes cleanly', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    assert.equal(env.unicode11s.length, 1);
    assert.equal(env.unicode11s[0].activated, true);
    assert.equal(env.terms[0].opts.allowProposedApi, true);
    assert.equal(env.terms[0].unicode.registered.version, '11');
    assert.equal(env.terms[0].unicode.activeVersion, '11');
    assert.equal(env.unicode11s[0].disposed, false);
    adapter.dispose();
    assert.equal(env.unicode11s[0].disposed, true);
    adapter.dispose();
    assert.equal(env.unicode11s.length, 1);

    // Absent proposed-API addon globals (for example a unit test stub): skip cleanly and leave allowProposedApi unset.
    const noAddon = env.makeAdapter({ Unicode11Addon: null, SearchAddon: null });
    await noAddon.mount(env.host);
    assert.equal(env.unicode11s.length, 1);
    assert.equal(Object.hasOwn(env.terms[1].opts, 'allowProposedApi'), false);
    assert.equal(env.terms[1].unicode.activeVersion, '6');
    noAddon.dispose();

    // Error during a later addon load still disposes the already-loaded Unicode11Addon.
    class FailingFitAddon {
      activate() { throw new Error('fit failed'); }
      dispose() {}
    }
    const failing = env.makeAdapter({ FitAddon: FailingFitAddon });
    await assert.rejects(() => failing.mount(env.host), /fit failed/);
    assert.equal(env.unicode11s.length, 2);
    assert.equal(env.unicode11s[1].disposed, true);
    assert.equal(env.terms[2].disposed, true);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3842): CT_TERM failed to load SearchAddon, dropped options or decoration colors,
// allowed >500-char regex queries, threw on invalid regex, or skipped clearing/disposing decorations.
test('CT_TERM forwards findNext/findPrevious with 500-char cap, catches errors, picks theme decorations, and disposes SearchAddon', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 80, rows: 24, terminalOptions: { theme: { background: '#0b0e14' } } });
    const search = env.searches[0];
    const term = env.terms[0];
    assert.equal(search.activated, true);
    assert.equal(term.opts.allowProposedApi, true);

    assert.equal(adapter.findNext('needle', { caseSensitive: true, regex: true, incremental: true }), true);
    assert.equal(search.calls[0].method, 'findNext');
    assert.equal(search.calls[0].term, 'needle');
    assert.equal(search.calls[0].opts.caseSensitive, true);
    assert.equal(search.calls[0].opts.regex, true);
    assert.equal(search.calls[0].opts.incremental, true);
    assert.match(search.calls[0].opts.decorations.matchBackground, /^#[0-9a-f]{6}$/i);
    assert.match(search.calls[0].opts.decorations.activeMatchBackground, /^#[0-9a-f]{6}$/i);
    const darkBg = search.calls[0].opts.decorations.matchBackground;

    // findPrevious omits incremental and uses light decoration colors after switching to a light theme.
    adapter.setTheme({ background: '#fbfcfe' });
    assert.equal(adapter.findPrevious('a'.repeat(650), { incremental: true }), true);
    assert.equal(search.calls[1].method, 'findPrevious');
    assert.equal(search.calls[1].term.length, env.CT.MAX_SEARCH_LEN);
    assert.equal(search.calls[1].opts.incremental, undefined);
    assert.notEqual(search.calls[1].opts.decorations.matchBackground, darkBg);

    // Empty query clears decorations and selection without invoking findNext.
    const callsBeforeEmpty = search.calls.length;
    assert.equal(adapter.findNext(''), false);
    assert.equal(search.calls.length, callsBeforeEmpty);
    assert.equal(search.cleared, 1);
    assert.equal(term.clearSelectionCalls, 1);

    // Invalid regex error thrown by SearchAddon is caught and clears stale decorations/selection.
    search.throwErr = new SyntaxError('invalid regex');
    assert.equal(adapter.findNext('[unclosed', { regex: true }), false);
    assert.equal(search.cleared, 2);
    assert.equal(term.clearSelectionCalls, 2);

    // dispose() clears decorations and disposes SearchAddon; subsequent calls return false safely.
    adapter.dispose();
    assert.equal(search.cleared, 3);
    assert.equal(search.disposed, true);
    assert.equal(adapter.findNext('needle'), false);
    assert.equal(adapter.clearSearch(), false);
  } finally {
    env.window.close();
  }
});

// Bug it catches (#3842): vendored @xterm/addon-search failed to load under window.SearchAddon.SearchAddon,
// broke case/regex matching, threw on malformed regex, or left selection after clearSearch().
test('CT_TERM integrates real vendored @xterm/addon-search for live match, regex, invalid-regex safety, and clear', async () => {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>', {
    runScripts: 'outside-only',
  });
  const { window } = dom;
  window.matchMedia = () => ({ matches: false, addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {} });
  window.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  window.requestAnimationFrame = (cb) => window.setTimeout(cb, 0);
  window.cancelAnimationFrame = (id) => window.clearTimeout(id);
  try {
    window.eval(XTERM_JS);
    window.eval(FIT_JS);
    window.eval(WEBLINKS_JS);
    window.eval(SEARCH_JS);
    window.eval(TERM_OSC52_SRC);
    window.eval(TERM_SEARCH_SRC);
    window.eval(STATUS_SRC);
    window.eval(TERMINAL_TOUCHSELECT_SRC);
    window.eval(SRC);
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document });
    await adapter.mount(window.document.getElementById('host'), { cols: 80, rows: 24 });
    await new Promise((resolve) => {
      adapter.write('Alpha beta ALPHA gamma\r\nerror err-42 happened\r\n', resolve);
    });

    assert.equal(adapter.findNext('alpha', { caseSensitive: false }), true);
    assert.equal(adapter.getSelection(), 'Alpha');
    assert.equal(adapter.findNext('alpha', { caseSensitive: false }), true);
    assert.equal(adapter.getSelection(), 'ALPHA');
    assert.equal(adapter.findPrevious('alpha', { caseSensitive: true }), false);
    assert.equal(adapter.findNext('err-\\d+', { regex: true }), true);
    assert.equal(adapter.getSelection(), 'err-42');

    // Malformed regex must not throw and must clear the active selection.
    assert.equal(adapter.findNext('[unclosed', { regex: true }), false);
    assert.equal(adapter.getSelection(), '');

    // clearSearch() clears the active selection after a successful match.
    assert.equal(adapter.findNext('gamma'), true);
    assert.equal(adapter.getSelection(), 'gamma');
    assert.equal(adapter.clearSearch(), true);
    assert.equal(adapter.getSelection(), '');

    adapter.dispose();
  } finally {
    window.close();
  }
});

// Bug it catches (#3844): ImageAddon mounted with unbounded or wrong options (e.g. sixelMaxSize instead of
// sixelSizeLimit), shared mutable option object across panes, enabled windowOptions size reports, or leaked on dispose.
test('mount loads one ImageAddon with bounded options, isolates option copies, and disposes it once', async () => {
  const env = makeEnv();
  try {
    const images = [];
    class FakeImageAddon {
      constructor(opts) {
        this.opts = { ...opts };
        opts.storageLimit = 9999; // Mutate to prove mount passes a fresh copy per pane.
        this.activated = false;
        this.disposeCalls = 0;
        images.push(this);
      }
      activate(t) { this.activated = Boolean(t); }
      dispose() { this.disposeCalls += 1; }
    }
    const wantOpts = {
      storageLimit: 64,
      pixelLimit: 16777216,
      sixelSizeLimit: 16 * 1024 * 1024,
      iipSizeLimit: 16 * 1024 * 1024,
      enableSizeReports: false,
    };

    const adapter1 = env.makeAdapter({ ImageAddon: FakeImageAddon });
    const adapter2 = env.makeAdapter({ ImageAddon: FakeImageAddon });
    await adapter1.mount(env.host);
    await adapter2.mount(env.host);

    assert.equal(images.length, 2);
    assert.equal(env.terms[0].addons.filter((a) => a instanceof FakeImageAddon).length, 1);
    assert.deepEqual(plain(images[0].opts), wantOpts);
    assert.deepEqual(plain(images[1].opts), wantOpts);
    assert.equal(images[0].activated, true);
    assert.equal(images[1].activated, true);

    adapter1.dispose();
    adapter1.dispose();
    assert.equal(images[0].disposeCalls, 1);
    assert.equal(images[1].disposeCalls, 0);
    adapter2.dispose();
    assert.equal(images[1].disposeCalls, 1);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3844): missing ImageAddon, constructor throw, or loadAddon/activate throw prevented terminal
// mounting or leaked a partially activated ImageAddon instance.
test('mount falls back cleanly when ImageAddon is missing or throws during construction or activation', async () => {
  const env = makeEnv();
  try {
    // 1. Missing addon (explicit null disables fallback to window.ImageAddon).
    env.window.ImageAddon = { ImageAddon: class { constructor() { throw new Error('must not be called'); } } };
    const missing = env.makeAdapter({ ImageAddon: null });
    await missing.mount(env.host);
    assert.equal(env.terms[0].opened, true);
    missing.dispose();

    // 2. Constructor throw leaves terminal mounted and functional.
    class ThrowingCtorAddon {
      constructor() { throw new Error('wasm blocked'); }
    }
    const ctorFail = env.makeAdapter({ ImageAddon: ThrowingCtorAddon });
    await ctorFail.mount(env.host);
    assert.equal(env.terms[1].opened, true);
    assert.equal(ctorFail.write('ok'), true);
    ctorFail.dispose();

    // 3. Activation throw disposes the partially constructed addon before clearing it.
    let partialDisposes = 0;
    class ThrowingActivateAddon {
      activate() { throw new Error('activate failed'); }
      dispose() { partialDisposes += 1; }
    }
    const activateFail = env.makeAdapter({ ImageAddon: ThrowingActivateAddon });
    await activateFail.mount(env.host);
    assert.equal(env.terms[2].opened, true);
    assert.equal(partialDisposes, 1);
    activateFail.dispose();
    assert.equal(partialDisposes, 1);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3844): real vendored addon-image.js fails to load through CT_TERM with xterm.js 6.0.0,
// turns on windowOptions size reports, or throws during disposal.
test('real vendored addon-image.js mounts through CT_TERM with size reports disabled and disposes cleanly', async () => {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>', {
    runScripts: 'outside-only',
  });
  const { window } = dom;
  window.matchMedia = () => ({ matches: false, addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {} });
  window.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  window.requestAnimationFrame = () => 1;
  window.cancelAnimationFrame = () => {};
  try {
    window.eval(XTERM_JS);
    window.eval(FIT_JS);
    window.eval(WEBLINKS_JS);
    window.eval(IMAGE_JS);
    window.eval(TERM_OSC52_SRC);
    window.eval(TERM_SEARCH_SRC);
    window.eval(STATUS_SRC);
    window.eval(TERMINAL_TOUCHSELECT_SRC);
    window.eval(SRC);
    let mountedTerm = null;
    let imageInstance = null;
    class SpyTerminal extends window.Terminal {
      constructor(opts) { super(opts); mountedTerm = this; }
    }
    class SpyImageAddon extends window.ImageAddon.ImageAddon {
      constructor(opts) { super(opts); imageInstance = this; }
    }
    const adapter = window.CT_TERM.createTermAdapter({
      win: window,
      doc: window.document,
      Terminal: SpyTerminal,
      ImageAddon: SpyImageAddon,
    });
    await adapter.mount(window.document.getElementById('host'), { cols: 80, rows: 24 });
    assert.ok(imageInstance, 'real vendored ImageAddon must instantiate');
    assert.equal(imageInstance.storageLimit, 64);
    assert.equal(mountedTerm.options.windowOptions?.getWinSizePixels, undefined);
    assert.equal(mountedTerm.options.windowOptions?.getCellSizePixels, undefined);
    assert.equal(mountedTerm.options.windowOptions?.getWinSizeChars, undefined);
    adapter.dispose();
  } finally {
    window.close();
  }
});

function setFakeLocalStorage(win, impl) {
  Object.defineProperty(win, 'localStorage', { configurable: true, get: impl });
}

// Bug it catches (#3845): LigaturesAddon loaded without opt-in, on corrupt/non-boolean/throwing localStorage,
// or reading conveyor-terminal-prefs-1 more than once or enabling allowProposedApi by default.
test('ligatures addon stays disabled by default and ignores invalid or throwing localStorage prefs', async () => {
  const cases = [
    () => ({ getItem: () => null }),
    () => ({ getItem: () => '' }),
    () => ({ getItem: () => '{bad json' }),
    () => ({ getItem: () => '[]' }),
    () => ({ getItem: () => JSON.stringify({ ligatures: false }) }),
    () => ({ getItem: () => JSON.stringify({ ligatures: 'true' }) }),
    () => ({ getItem: () => JSON.stringify({ ligatures: 1 }) }),
    () => { throw new Error('storage blocked'); },
  ];
  const env = makeEnv();
  try {
    let constructs = 0;
    class FakeLigaturesAddon {
      constructor() { constructs += 1; }
      activate() {}
      dispose() {}
    }
    for (let i = 0; i < cases.length; i += 1) {
      const storageFactory = cases[i];
      let reads = 0;
      setFakeLocalStorage(env.window, () => {
        const store = storageFactory();
        return {
          getItem(key) {
            assert.equal(key, 'conveyor-terminal-prefs-1');
            reads += 1;
            return store.getItem(key);
          },
        };
      });
      // Omit Unicode11Addon/SearchAddon so allowProposedApi reflects only ligatures.
      const adapter = env.makeAdapter({
        Unicode11Addon: null,
        SearchAddon: null,
        LigaturesAddon: FakeLigaturesAddon,
      });
      await adapter.mount(env.host);
      assert.equal(constructs, 0);
      assert.equal(env.terms[i].opts.allowProposedApi, undefined);
      assert.ok(reads <= 1, `expected at most 1 localStorage read, got ${reads}`);
      adapter.dispose();
    }
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3845): opt-in ligatures fails to enable allowProposedApi, constructs more than one
// LigaturesAddon, reads localStorage repeatedly, or leaks the addon on unmount or mount rollback.
test('ligatures addon loads once when opted in and disposes on unmount and mount rollback', async () => {
  const env = makeEnv();
  const instances = [];
  let reads = 0;
  class FakeLigaturesAddon {
    constructor() {
      this.activated = false;
      this.disposed = false;
      instances.push(this);
    }
    activate(t) { this.activated = Boolean(t); }
    dispose() { this.disposed = true; }
  }
  setFakeLocalStorage(env.window, () => ({
    getItem(key) {
      assert.equal(key, 'conveyor-terminal-prefs-1');
      reads += 1;
      return JSON.stringify({ ligatures: true });
    },
  }));
  try {
    // Omit Unicode11Addon/SearchAddon so allowProposedApi is proven to come from ligatures.
    const adapter = env.makeAdapter({
      Unicode11Addon: null,
      SearchAddon: null,
      LigaturesAddon: FakeLigaturesAddon,
    });
    await adapter.mount(env.host);
    assert.equal(reads, 1);
    assert.equal(instances.length, 1);
    assert.equal(instances[0].activated, true);
    assert.equal(instances[0].disposed, false);
    assert.equal(env.terms[0].opts.allowProposedApi, true);
    adapter.dispose();
    assert.equal(instances[0].disposed, true);

    // Mount rollback: if a step after ligatures load throws, the addon is disposed during rollback.
    const rollbackAdapter = env.makeAdapter({
      LigaturesAddon: FakeLigaturesAddon,
      Terminal: class extends env.terms[0].constructor {
        open(el) {
          super.open(el);
          Object.defineProperty(this, 'textarea', {
            configurable: true,
            get() { throw new Error('textarea boom'); },
          });
        }
      },
    });
    await assert.rejects(() => rollbackAdapter.mount(env.host, { inputMode: 'none' }), /textarea boom/);
    assert.equal(instances.length, 2);
    assert.equal(instances[1].disposed, true);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3845): a throwing LigaturesAddon constructor or loadAddon/activate breaks terminal mount
// or leaks a half-activated addon without disposing it.
test('ligatures addon constructor and activation errors fall back cleanly without breaking mount', async () => {
  const env = makeEnv();
  setFakeLocalStorage(env.window, () => ({
    getItem: () => JSON.stringify({ ligatures: true }),
  }));
  try {
    class CtorThrowsAddon {
      constructor() { throw new Error('missing font access'); }
      activate() {}
      dispose() {}
    }
    const a1 = env.makeAdapter({ LigaturesAddon: CtorThrowsAddon });
    await a1.mount(env.host);
    assert.equal(env.terms[0].opened, true);
    assert.equal(env.fits[0].activated, true);
    a1.dispose();
    assert.equal(env.terms[0].disposed, true);

    let failedDisposed = 0;
    class ActivateThrowsAddon {
      constructor() { this.disposed = false; }
      activate() { throw new Error('renderer incompatible'); }
      dispose() { this.disposed = true; failedDisposed += 1; }
    }
    const a2 = env.makeAdapter({ LigaturesAddon: ActivateThrowsAddon });
    await a2.mount(env.host);
    assert.equal(env.terms[1].opened, true);
    assert.equal(failedDisposed, 1, 'half-activated addon must be disposed on load failure');
    a2.dispose();
    assert.equal(failedDisposed, 1, 'failed addon must not be disposed a second time');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3848): CT_TERM fails to load ProgramStatusAddon, forwards unvalidated OSC 7501 states/kinds,
// leaves bidi/invisible chars or >40-char labels untruncated, crashes when absent, or leaks addon/subscription on error/dispose.
test('ProgramStatusAddon loads once, normalizes OSC 7501 records, unsubscribes, skips when absent, and disposes cleanly', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const seen = [];
    const unsub = adapter.onProgramStatusChange((s) => seen.push(plain(s)));
    await adapter.mount(env.host);
    assert.equal(env.programStatuses.length, 1);
    const addon = env.programStatuses[0];
    assert.equal(addon.activated, true);
    assert.equal(addon.disposed, false);

    // Picks newest valid record, ignores unknown trailing state, clamps progress, strips bidi/invisible chars, truncates to 40 code points.
    const longEmojiLabel = 'A'.repeat(39) + '\u{1F973}overflow';
    addon.emit([
      { state: 'blocked', kind: 'permission', progress: 150, title: `\u202e\u200b  ${longEmojiLabel}` },
      { state: 'running', title: 'ignored unknown state' },
    ]);
    // Falls back to message when sanitized title is empty; drops invalid kind and drops progress on non-active state.
    addon.emit([{ state: 'done', kind: 'permission', progress: 50, title: '\u200b\u202e\ufeff', message: 'Tests\tpassed' }]);
    // Empty list clears status to null.
    addon.emit([]);
    // Unknown-only list also normalizes to null.
    addon.emit([{ state: 'bogus' }]);
    assert.deepEqual(seen, [
      { state: 'blocked', kind: 'permission', progress: 100, label: 'A'.repeat(39) + '\u{1F973}' },
      // One record fewer than before, so a removal. Without the mark, a split session shows an old "done" as a new turn.
      { state: 'done', label: 'Tests passed', removed: true },
      null,
      null,
    ]);

    // Unsubscribe stops further updates.
    unsub();
    addon.emit([{ state: 'error', app: 'agent' }]);
    assert.equal(seen.length, 4);

    adapter.dispose();
    assert.equal(addon.subDisposed, true);
    assert.equal(addon.disposed, true);
    adapter.dispose();
    assert.equal(env.programStatuses.length, 1);

    // Absent addon global (for example unit stubs and term-chain.mjs) skips cleanly.
    const noAddon = env.makeAdapter({ ProgramStatusAddon: null });
    await noAddon.mount(env.host);
    assert.equal(env.programStatuses.length, 1);
    noAddon.dispose();

    // Error during a later addon load still disposes the already-subscribed ProgramStatusAddon.
    class FailingFitAddon {
      activate() { throw new Error('fit failed'); }
      dispose() {}
    }
    const failing = env.makeAdapter({ FitAddon: FailingFitAddon });
    await assert.rejects(() => failing.mount(env.host), /fit failed/);
    assert.equal(env.programStatuses.length, 2);
    assert.equal(env.programStatuses[1].subDisposed, true);
    assert.equal(env.programStatuses[1].disposed, true);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3845): vendored addon-ligatures.js fails to load or activate against vendored xterm.js 6.0.0,
// omits fontFeatureSettings, or leaks its character joiner on dispose.
test('real vendored xterm.js loads, activates, and disposes vendored addon-ligatures.js when opted in', async () => {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>', {
    runScripts: 'dangerously',
    url: 'https://board.example.com/terminal',
  });
  const { window } = dom;
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {}, addListener() {}, removeListener() {} });
  window.ResizeObserver = class { observe() {} disconnect() {} };
  window.requestAnimationFrame = () => 1;
  window.cancelAnimationFrame = () => {};
  window.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ ligatures: true }));
  try {
    window.eval(XTERM_JS);
    window.eval(FIT_JS);
    window.eval(WEBLINKS_JS);
    window.eval(LIGATURES_JS);
    window.eval(TERM_OSC52_SRC);
    window.eval(TERM_SEARCH_SRC);
    window.eval(STATUS_SRC);
    window.eval(TERMINAL_TOUCHSELECT_SRC);
    window.eval(SRC);
    const joinerCalls = [];
    const deregisterCalls = [];
    const RealTerminal = window.Terminal;
    class TrackingTerminal extends RealTerminal {
      registerCharacterJoiner(handler) {
        const id = super.registerCharacterJoiner(handler);
        joinerCalls.push(id);
        return id;
      }
      deregisterCharacterJoiner(id) {
        deregisterCalls.push(id);
        return super.deregisterCharacterJoiner(id);
      }
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document, Terminal: TrackingTerminal });
    await adapter.mount(window.document.getElementById('host'), {
      cols: 80,
      rows: 24,
      terminalOptions: { fontFamily: 'Fira Code, monospace' },
    });
    const el = window.document.querySelector('#host .xterm');
    assert.ok(el, 'expected mounted .xterm element');
    assert.equal(el.style.fontFeatureSettings, '"calt"');
    assert.equal(joinerCalls.length, 1);
    assert.equal(deregisterCalls.length, 0);
    adapter.dispose();
    assert.equal(el.style.fontFeatureSettings, '');
    assert.deepEqual(deregisterCalls, joinerCalls);
  } finally {
    window.close();
  }
});

// Bug it catches (#3846): ct-term.js failed to load ProgressAddon, dropped OSC 9;4 events,
// forwarded unnormalized states/values, or leaked onChange listeners after dispose().
test('real vendored ProgressAddon parses OSC 9;4, clamps values, drops invalid states, and disposes cleanly', async () => {
  const env = makeRealXtermEnv({ scripts: [PROGRESS_JS] });
  const { window, host } = env;
  try {
    const RealProgressAddon = window.ProgressAddon.ProgressAddon;
    let instance = null;
    class SpyProgressAddon extends RealProgressAddon {
      constructor() { super(); instance = this; }
    }
    const adapter = window.CT_TERM.createTermAdapter({
      win: window,
      doc: window.document,
      ProgressAddon: SpyProgressAddon,
    });
    const events = [];
    const unsub = adapter.onProgressChange((ev) => events.push(plain(ev)));
    await adapter.mount(host, { cols: 80, rows: 24 });

    // Real OSC 9;4 sequences over the xterm parser: normal, error, indeterminate, pause, remove, and >100 clamp.
    await new Promise((resolve) => {
      adapter.write(
        `${ESC}]9;4;1;42\x07${ESC}]9;4;1;150\x07${ESC}]9;4;2;15\x07${ESC}]9;4;3\x07${ESC}]9;4;4;80\x07${ESC}]9;4;0;99\x07`,
        resolve,
      );
    });
    assert.deepEqual(events, [
      { state: 1, value: 42 },
      { state: 1, value: 100 },
      { state: 2, value: 15 },
      { state: 3, value: 15 },
      { state: 4, value: 80 },
      { state: 0, value: 0 },
    ]);

    // Direct addon mutations verify strict integer-state filtering and float/negative/NaN value clamping.
    events.length = 0;
    const origWarn = window.console.warn;
    window.console.warn = () => {};
    try {
      instance.progress = { state: 1.5, value: 50 };
      instance.progress = { state: 5, value: 50 };
      instance.progress = { state: 1, value: -10 };
      instance.progress = { state: 1, value: 42.9 };
      instance.progress = { state: 1, value: Number.NaN };
      instance.progress = { state: 0, value: 75 };
    } finally {
      window.console.warn = origWarn;
    }
    assert.deepEqual(events, [
      { state: 1, value: 0 },
      { state: 1, value: 42 },
      { state: 1, value: 0 },
      { state: 0, value: 0 },
    ]);

    // Unsubscribing stops delivery to that listener; dispose() stops delivery and disposes the addon cleanly.
    events.length = 0;
    const afterUnsub = [];
    adapter.onProgressChange((ev) => afterUnsub.push(plain(ev)));
    unsub();
    instance.progress = { state: 1, value: 10 };
    assert.deepEqual(events, []);
    assert.deepEqual(afterUnsub, [{ state: 1, value: 10 }]);

    let addonDisposed = 0;
    const origDispose = instance.dispose.bind(instance);
    instance.dispose = () => { addonDisposed += 1; origDispose(); };
    adapter.dispose();
    assert.equal(addonDisposed, 1);
    instance.progress = { state: 1, value: 90 };
    assert.deepEqual(afterUnsub, [{ state: 1, value: 10 }]);
  } finally {
    window.close();
  }
});

// Bug it catches (#3847 slice 1): hidden-tab transition only settled one in-flight chunk, or an earlier chunk's
// callback firing during a later chunk's synchronous term.write() saw state.inWrite === true and never settled.
test('unblocked writes settle multiple in-flight chunks on hide and ignore another chunk inWrite flag', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];

    // Dispatch 3 chunks in flight before hiding; all 3 settle when visibility switches to hidden.
    const done = [];
    adapter.write(new Uint8Array(16 * 1024), () => done.push(0));
    adapter.write(new Uint8Array(16 * 1024), () => done.push(1));
    adapter.write(new Uint8Array(16 * 1024), () => done.push(2));
    assert.equal(term.writes.length, 3);
    assert.equal(term.writeCallbacks.length, 3);
    const stale = term.writeCallbacks.splice(0);
    env.setVisibility('hidden');
    assert.deepEqual(done, [0, 1, 2]);
    for (const cb of stale) cb();
    assert.deepEqual(done, [0, 1, 2]);

    // Back to visible: fire chunk 0 callback synchronously inside chunk 1's term.write() (while state.inWrite is true).
    env.setVisibility('visible');
    const origWrite = term.write.bind(term);
    let sawFirst = false;
    let injected = false;
    let reentrantSettled = 0;
    term.write = (chunk, cb) => {
      if (!sawFirst) {
        sawFirst = true;
        return origWrite(chunk, cb);
      }
      if (!injected) {
        injected = true;
        term.writeCallbacks.shift()();
      }
      return origWrite(chunk, cb);
    };
    assert.equal(adapter.write(new Uint8Array(256 * 1024), () => { reentrantSettled += 1; }), false);
    assert.deepEqual(bp, [true]);
    // 1 chunk (16 KiB) was already settled re-entrantly during chunk 1's write; 11 more drop remaining to 64 KiB.
    for (let i = 0; i < 10; i += 1) term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true]);
    term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true, false]);
    while (term.writeCallbacks.length > 0) term.writeCallbacks.shift()();
    assert.equal(reentrantSettled, 1);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3894): installCustomKeys dropped onPasteShortcut forwarding, ran it before Shift+Enter,
// or let real xterm.js emit raw 0x16 / suppress native paste / double-paste on Ctrl+V and Ctrl+Shift+V.
test('real vendored xterm.js honors onPasteShortcut for non-Mac Ctrl+V, macOS Ctrl+V, Ctrl+Shift+V, Cmd+V, and single-line native paste', async () => {
  const env = makeRealXtermEnv({ scripts: [TERMINAL_UI_SRC, TERMINAL_FIND_SRC, TERMINAL_PASTE_SRC] });
  const { window, doc, host } = env;
  try {
    let platform = 'Linux x86_64';
    Object.defineProperty(window.navigator, 'platform', { configurable: true, get: () => platform });
    const clipboardReads = [];
    Object.defineProperty(window.navigator, 'clipboard', {
      configurable: true,
      get: () => ({
        read: async () => {
          clipboardReads.push('read');
          return [{ types: ['text/plain'], getType: async () => new Blob(['clip-text'], { type: 'text/plain' }) }];
        },
        readText: async () => { clipboardReads.push('readText'); throw new Error('readText must not be called'); },
      }),
    });

    const panes = doc.createElement('main');
    const paneHost = doc.createElement('div');
    const findBar = doc.createElement('div');
    paneHost.appendChild(host);
    panes.appendChild(paneHost);
    panes.appendChild(findBar);
    doc.body.appendChild(panes);

    let mountedTerm = null;
    class SpyTerminal extends window.Terminal {
      constructor(options) { super(options); mountedTerm = this; }
    }
    const ws = { readyState: 1 };
    const entry = { id: 's-paste', ws, adapter: null };
    const ctx = {
      els: { panes, paneHost, findBar },
      state: { activeId: 's-paste', openModal: null, unlocked: true, unloading: false, sessions: [{ id: 's-paste' }], tabs: new Map([['s-paste', entry]]) },
      ui: { historyOpen: false },
      actions: { isPulseSheetOpen: () => false, showNotice: () => {} },
    };
    const adapter = window.CT_TERM.createTermAdapter({
      win: window,
      doc,
      Terminal: SpyTerminal,
      onPasteShortcut: (ev) => window.DASH_TERM_PASTE.handlePasteShortcut(ctx, ev),
    });
    entry.adapter = adapter;
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(host, { cols: 80, rows: 24 });

    // Non-Mac Ctrl+V returns false without preventDefault and emits no 0x16.
    const fireKey = (props) => {
      const ev = new window.KeyboardEvent('keydown', { key: 'v', keyCode: 86, bubbles: true, cancelable: true, ...props });
      mountedTerm.textarea.dispatchEvent(ev);
      return ev;
    };
    const winCtrlV = fireKey({ ctrlKey: true });
    assert.equal(winCtrlV.defaultPrevented, false);
    assert.deepEqual(inputs, []);
    assert.deepEqual(clipboardReads, []);

    // Single-line native paste on textarea emits once (no double-paste from xterm's element listener).
    const nativePaste = new window.Event('paste', { bubbles: true, cancelable: true });
    nativePaste.clipboardData = { getData: (t) => (t === 'text/plain' ? 'once' : '') };
    mountedTerm.textarea.dispatchEvent(nativePaste);
    assert.deepEqual(inputs, ['once']);
    inputs.length = 0;

    // Ctrl+Shift+V prevents default, emits no 0x16, and pastes clipboard text via handleTouchPaste.
    const ctrlShiftV = fireKey({ ctrlKey: true, shiftKey: true, key: 'V' });
    assert.equal(ctrlShiftV.defaultPrevented, true);
    await new Promise((r) => setTimeout(r, 0));
    await new Promise((r) => setTimeout(r, 0));
    assert.deepEqual(clipboardReads, ['read']);
    assert.deepEqual(inputs, ['clip-text']);
    inputs.length = 0;
    clipboardReads.length = 0;

    // macOS Ctrl+V prevents default, emits no 0x16, and pastes via handleTouchPaste; Cmd+V passes through untouched.
    platform = 'MacIntel';
    const macCtrlV = fireKey({ ctrlKey: true });
    assert.equal(macCtrlV.defaultPrevented, true);
    await new Promise((r) => setTimeout(r, 0));
    await new Promise((r) => setTimeout(r, 0));
    assert.deepEqual(clipboardReads, ['read']);
    assert.deepEqual(inputs, ['clip-text']);
    inputs.length = 0;
    clipboardReads.length = 0;

    const macCmdV = fireKey({ metaKey: true });
    assert.equal(macCmdV.defaultPrevented, false);
    assert.deepEqual(inputs, []);
    assert.deepEqual(clipboardReads, []);

    // Shift+Enter still runs before onPasteShortcut.
    const shiftEnter = fireKey({ key: 'Enter', keyCode: 13, shiftKey: true });
    assert.equal(shiftEnter.defaultPrevented, true);
    assert.deepEqual(inputs, [`${ESC}\r`]);

    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3894): omitting onPasteShortcut threw or blocked keydown handling.
test('installCustomKeys passes Ctrl+V through when onPasteShortcut is omitted', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const ret = env.terms[0].customKeyHandler({ type: 'keydown', key: 'v', ctrlKey: true, shiftKey: false, altKey: false, metaKey: false, isComposing: false });
    assert.equal(ret, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#0 F1): vendored xterm.js SelectionService clears selection when rows change inside
// state.term.resize(), so preserveTouchSelection must keep the selection and overlay across row shrinks.
test('real vendored xterm.js keeps touch selection and overlay when preserveTouchSelection shrinks rows', async () => {
  const env = makeRealXtermEnv();
  const { window, doc, host } = env;
  try {
    let mountedTerm = null;
    class SpyTerminal extends window.Terminal {
      constructor(options) {
        super(options);
        mountedTerm = this;
      }
    }
    const holdTimers = [];
    const origSetTimeout = window.setTimeout;
    const origClearTimeout = window.clearTimeout;
    host.getBoundingClientRect = () => ({ left: 0, top: 0, width: 320, height: 160 });

    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc, Terminal: SpyTerminal });
    await adapter.mount(host, { cols: 20, rows: 5 });
    const screen = host.querySelector('.xterm-screen');
    screen.getBoundingClientRect = () => ({ left: 0, top: 0, width: 160, height: 80 });

    await new Promise((resolve) => { adapter.write('git status --short\r\nline two\r\n', resolve); });
    window.setTimeout = (fn, ms) => {
      if (ms === window.DASH_TERM_TOUCHSELECT.TOUCH_HOLD_MS) {
        holdTimers.push(fn);
        return holdTimers.length;
      }
      return origSetTimeout.call(window, fn, ms);
    };
    window.clearTimeout = (id) => {
      if (typeof id === 'number' && id >= 1 && id <= holdTimers.length) {
        holdTimers[id - 1] = null;
        return;
      }
      origClearTimeout.call(window, id);
    };
    const evStart = new window.Event('touchstart', { bubbles: true, cancelable: true });
    evStart.touches = [{ identifier: 1, clientX: 6 * 8 + 2, clientY: 2 }];
    mountedTerm.element.dispatchEvent(evStart);
    for (const fn of holdTimers.splice(0)) if (fn) fn();
    window.setTimeout = origSetTimeout;
    window.clearTimeout = origClearTimeout;
    const evEnd = new window.Event('touchend', { bubbles: true, cancelable: true });
    evEnd.touches = [];
    mountedTerm.element.dispatchEvent(evEnd);
    assert.equal(mountedTerm.getSelection(), 'status');

    adapter.preserveTouchSelection(() => {
      adapter.resize(20, 4);
    });
    const layer = host.querySelector('.touch-sel-layer');
    assert.equal(mountedTerm.getSelection(), 'status');
    assert.equal(layer.hidden, false);
    assert.equal(host.querySelector('.touch-sel-handle-start').hidden, false);
    assert.equal(host.querySelector('.touch-sel-copy').hidden, false);

    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4501): vendored xterm.js _reflowSmaller lacked a h>=0 guard in its circular-buffer
// insertion loop, so narrowing a full scrollback buffer wrapped negative indices and overwrote the active prompt.
test('real vendored xterm.js reflow guard prevents negative buffer indices and preserves the active prompt', async () => {
  const env = makeRealXtermEnv();
  const { window, host } = env;
  try {
    const term = new window.Terminal({ cols: 40, rows: 4, scrollback: 2 });
    term.open(host);
    const lines = term._core._bufferService.buffer.lines;
    const origSet = lines.set.bind(lines);
    const negIndices = [];
    lines.set = (idx, val) => {
      if (idx < 0) negIndices.push(idx);
      return origSet(idx, val);
    };
    const payload = `roll\r\n${'A'.repeat(24)}\r\nx0\r\nx1\r\nx2\r\nx3\r\nPROMPT>`;
    await new Promise((resolve) => { term.write(payload, resolve); });
    const promptBefore = term.buffer.active
      .getLine(term.buffer.active.baseY + term.buffer.active.cursorY)
      .translateToString(true);
    assert.equal(promptBefore, 'PROMPT>');
    assert.equal(lines.length, lines.maxLength);
    assert.ok(lines._startIndex > 0, 'scrollback must have rolled over so negative indices wrap into the buffer');

    term.resize(8, 4);

    const promptAfter = term.buffer.active
      .getLine(term.buffer.active.baseY + term.buffer.active.cursorY)
      .translateToString(true);
    assert.deepEqual(negIndices, [], 'reflow must not call lines.set with a negative index');
    assert.equal(promptAfter, 'PROMPT>', 'active prompt must not be overwritten during narrow reflow');
    term.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4502): SearchAddon onDidChangeResults events were dropped or leaked on dispose,
// hiding live match counts from the Find strip.
test('onSearchResults forwards SearchAddon result counts and disposes cleanly on unmount', async () => {
  const env = makeEnv();
  try {
    let emitted = null;
    let disposed = false;
    class FakeSearchAddon {
      activate() {}
      dispose() {}
      clearDecorations() {}
      onDidChangeResults(cb) {
        emitted = cb;
        return { dispose() { disposed = true; } };
      }
      findNext() { emitted({ resultIndex: 2, resultCount: 12 }); return true; }
      findPrevious() { emitted({ resultIndex: 1, resultCount: 12 }); return true; }
    }
    const adapter = env.makeAdapter({ SearchAddon: FakeSearchAddon });
    await adapter.mount(env.host);
    const seen = [];
    const unsub = adapter.onSearchResults((ev) => seen.push(plain(ev)));
    adapter.findNext('foo', {});
    adapter.findPrevious('foo', {});
    assert.deepEqual(seen, [
      { resultIndex: 2, resultCount: 12 },
      { resultIndex: 1, resultCount: 12 },
    ]);
    unsub();
    adapter.findNext('foo', {});
    assert.equal(seen.length, 2);
    adapter.dispose();
    assert.equal(disposed, true);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4502): desktop editing chords (Cmd+Backspace/Delete/Left/Right/Up/Down,
// Ctrl+Enter, Ctrl+Shift+C) failed to emit expected sequences, scroll actions, or copy selection.
test('installCustomKeys handles macOS and Linux editing chords including Kitty Cmd+Left/Right', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const sent = [];
    const copied = [];
    await adapter.mount(env.host);
    const term = env.terms[0];
    let topCalls = 0;
    let bottomCalls = 0;
    term.scrollToTop = () => { topCalls += 1; };
    term.scrollToBottom = () => { bottomCalls += 1; };
    term.getSelection = () => 'picked';
    adapter.onUserInput((d) => sent.push(d));
    Object.defineProperty(env.window.navigator, 'platform', { configurable: true, value: 'MacIntel' });
    // Re-mount on MacIntel with onCopySelection wired.
    adapter.dispose();
    const macAdapter = env.makeAdapter({ onCopySelection: (t) => copied.push(t) });
    await macAdapter.mount(env.host);
    const macTerm = env.terms[1];
    macTerm.scrollToTop = () => { topCalls += 1; };
    macTerm.scrollToBottom = () => { bottomCalls += 1; };
    macTerm.getSelection = () => 'picked';
    macAdapter.onUserInput((d) => sent.push(d));

    const fire = (ev) => macTerm.customKeyHandler(Object.assign({ type: 'keydown', preventDefault() {} }, ev));
    assert.equal(fire({ key: 'Backspace', metaKey: true }), false);
    assert.equal(fire({ key: 'Delete', metaKey: true }), false);
    assert.equal(fire({ key: 'ArrowLeft', metaKey: true }), false);
    assert.equal(fire({ key: 'ArrowRight', metaKey: true }), false);
    assert.equal(fire({ key: 'ArrowUp', metaKey: true }), false);
    assert.equal(fire({ key: 'ArrowDown', metaKey: true }), false);
    assert.equal(fire({ key: 'Enter', ctrlKey: true }), false);
    assert.equal(fire({ key: 'C', ctrlKey: true, shiftKey: true }), false);
    assert.deepEqual(sent, ['\x15', '\x0b', '\x01', '\x05', `${ESC}[13;5u`]);
    assert.equal(topCalls, 1);
    assert.equal(bottomCalls, 1);
    assert.deepEqual(copied, ['picked']);

    // Enable Kitty keyboard flags via CSI >1u and verify Cmd+Left/Right emit CSI H / CSI F.
    sent.length = 0;
    macTerm.triggerCsi('>', 'u', [1]);
    fire({ key: 'ArrowLeft', metaKey: true });
    fire({ key: 'ArrowRight', metaKey: true });
    assert.deepEqual(sent, [`${ESC}[H`, `${ESC}[F`]);

    // Reset terminal modes clears Kitty flags, modifyOtherKeys, and writes local reset seq only.
    sent.length = 0;
    const writesBefore = macTerm.writes.length;
    assert.equal(macAdapter.resetTerminalModes(), true);
    assert.deepEqual(sent, []);
    assert.equal(macTerm.writes.length, writesBefore + 1);
    const rawReset = macTerm.writes.at(-1);
    const resetText = typeof rawReset === 'string' ? rawReset : new TextDecoder().decode(rawReset);
    assert.match(resetText, /\x1b\[\?1000l.*\x1b\[\?1049l.*\x1b\[\?2004l.*\x1b\[\?2026l.*\x1b\[=0;1u\x1b\[>4;0m/);
    fire({ key: 'ArrowLeft', metaKey: true });
    assert.deepEqual(sent, ['\x01']);

    macAdapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4502): getRecentContext failed to join soft-wrapped rows or exceeded the 800-row cap.
test('getRecentContext joins soft-wrapped rows and caps output to requested row count', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const rows = [
      { text: 'older line', isWrapped: false },
      { text: 'first ', isWrapped: false },
      { text: 'part', isWrapped: true },
      { text: 'next line', isWrapped: false },
    ];
    term.buffer = {
      active: {
        length: rows.length,
        getLine: (i) => ({
          isWrapped: rows[i].isWrapped,
          translateToString: (trim) => (trim ? rows[i].text.trimEnd() : rows[i].text),
        }),
      },
    };
    assert.equal(adapter.getRecentContext(3), 'first part\nnext line');
    assert.equal(adapter.getRecentContext(800), 'older line\nfirst part\nnext line');
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4502): applyPrefs failed to update cursor, contrast, option-as-meta, fontSize, palette,
// copyOnSelect, or live LigaturesAddon toggle. The default font lacks joined signs.
test('applyPrefs updates mounted adapter options and toggles LigaturesAddon live', async () => {
  const env = makeEnv();
  try {
    let ligCount = 0;
    let ligDisposed = 0;
    class FakeLigaturesAddon {
      constructor() { ligCount += 1; }
      activate() {}
      dispose() { ligDisposed += 1; }
    }
    const loads = [];
    const notices = [];
    let fits = 0;
    env.doc.fonts = new Set();
    env.window.FontFace = class {
      constructor(family, source, { weight }) {
        Object.assign(this, { family, source, weight });
      }
      load() {
        return new Promise((resolve, reject) => loads.push({ face: this, finish: () => resolve(this), reject }));
      }
    };
    const adapter = env.makeAdapter({
      LigaturesAddon: FakeLigaturesAddon,
      onFontChange: () => { fits += 1; },
      onNotice: (text) => notices.push(text),
    });
    const mount = { terminalOptions: { fontFamily: 'Menlo, monospace' } };
    await adapter.mount(env.host, mount);
    assert.equal(loads.length, 0);
    const term = env.terms[0];
    adapter.applyPrefs({
      palette: 'light',
      fontSize: 18,
      contrast: 'enhanced',
      cursorStyle: 'bar',
      cursorBlink: false,
      ligatures: true,
      copyOnSelect: true,
      macOptionIsMeta: true,
    });
    assert.equal(term.options.fontSize, 18);
    assert.equal(term.options.minimumContrastRatio, 7);
    assert.equal(term.options.cursorStyle, 'bar');
    assert.equal(term.options.cursorBlink, false);
    assert.equal(term.options.macOptionIsMeta, true);
    assert.equal(term.options.theme.background, '#e6e9ef');
    assert.equal(term.options.theme.foreground, '#2b3040');
    assert.equal(term.options.theme.yellow, '#8a5a00');
    assert.equal(ligCount, 1);
    assert.equal(ligDisposed, 0);

    loads[0].finish();
    loads[1].reject(new Error('offline'));
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(term.options.fontFamily, 'Menlo, monospace');
    assert.match(notices[0], /Fira Code.*offline/);
    adapter.applyPrefs({ ligatures: false });
    assert.equal(ligDisposed, 1);
    adapter.applyPrefs({ ligatures: true });
    // Switch tabs during the shared download. Only still-open, unlocked panes may take the result.
    adapter.setVisible(false);
    setFakeLocalStorage(env.window, () => ({ getItem: () => JSON.stringify({ ligatures: true }) }));
    let unlocked = true;
    const other = env.makeAdapter({ isCurrent: () => unlocked });
    await other.mount(env.doc.createElement('div'), mount);
    const closed = env.makeAdapter();
    await closed.mount(env.doc.createElement('div'), mount);
    closed.dispose();
    unlocked = false;
    loads[2].finish();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(term.options.fontFamily, 'Menlo, monospace', 'wait for bold too');
    loads[3].finish();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(term.options.fontFamily, '"Fira Code", Menlo, monospace');
    assert.equal(env.terms[1].options.fontFamily, 'Menlo, monospace', 'ignore late load after lock');
    assert.equal(env.terms[2].options.fontFamily, 'Menlo, monospace', 'ignore late load after close');
    other.dispose();
    assert.equal(fits, 1);
    assert.deepEqual([...env.doc.fonts].map((face) => face.weight), ['400', '700']);
    adapter.applyPrefs({ ligatures: false });
    assert.equal(term.options.fontFamily, 'Menlo, monospace');
    assert.equal(fits, 2);
    adapter.dispose();

    const reopened = env.makeAdapter({ LigaturesAddon: FakeLigaturesAddon });
    await reopened.mount(env.host, mount);
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(env.terms.at(-1).options.fontFamily, '"Fira Code", Menlo, monospace');
    assert.equal(loads.length, 4, 'reuse the loaded faces');
    reopened.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4596): contrastRatioFor ignored background lightness and setTheme left minimumContrastRatio stale
// when the Board theme changed live under Follow Board.
test('minimumContrastRatio tracks light and dark backgrounds across mount, applyPrefs, and setTheme', async () => {
  const env = makeEnv();
  try {
    const prefsApi = env.window.CT_TERM_PREFS;
    const dark = prefsApi.buildTheme('', '', 'dark');
    const light = prefsApi.buildTheme('', '', 'light');
    assert.equal(light.background, '#e6e9ef');
    assert.equal(light.foreground, '#2b3040');
    assert.equal(dark.background, '#0b0e14');
    assert.equal(prefsApi.contrastRatioFor('standard', light.background), 4.5);
    assert.equal(prefsApi.contrastRatioFor('enhanced', light.background), 7);
    assert.equal(prefsApi.contrastRatioFor('standard', dark.background), 1);
    assert.equal(prefsApi.contrastRatioFor('enhanced', dark.background), 4.5);

    const store = new Map();
    setFakeLocalStorage(env.window, () => ({
      getItem: (k) => (store.has(k) ? store.get(k) : null),
      setItem: (k, v) => { store.set(k, String(v)); },
    }));

    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { terminalOptions: { theme: dark } });
    const term = env.terms[0];
    assert.equal(term.options.minimumContrastRatio, 1);

    assert.equal(adapter.setTheme(light), true);
    assert.equal(term.options.theme.background, '#e6e9ef');
    assert.equal(term.options.minimumContrastRatio, 4.5);

    adapter.applyPrefs({ palette: 'follow', contrast: 'enhanced' });
    assert.equal(term.options.minimumContrastRatio, 7);

    assert.equal(adapter.setTheme(dark), true);
    assert.equal(term.options.theme.background, '#0b0e14');
    assert.equal(term.options.minimumContrastRatio, 4.5);

    adapter.applyPrefs({ palette: 'light', contrast: 'standard' });
    assert.equal(term.options.theme.background, '#e6e9ef');
    assert.equal(term.options.minimumContrastRatio, 4.5);
    adapter.dispose();

    store.set(prefsApi.PREFS_STORE_KEY, JSON.stringify({ palette: 'follow', contrast: 'enhanced' }));
    const lightAdapter = env.makeAdapter();
    await lightAdapter.mount(env.host, { terminalOptions: { theme: light } });
    assert.equal(env.terms[1].options.minimumContrastRatio, 7);
    lightAdapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4502): filePaths dropped line numbers on :line, :line-end, #L<line>, and (line,col).
test('CT_TERM_LINKS.filePaths extracts positive line numbers from all supported suffixes', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-term-links.js', import.meta.url), 'utf8'), { window });
  const pick = (token) => [...window.CT_TERM_LINKS.filePaths(token)].map((m) => ({ filePath: m.filePath, line: m.line }));
  assert.deepEqual(pick('.claude/dashboard/terminal.js:42'), [{ filePath: '.claude/dashboard/terminal.js', line: 42 }]);
  assert.deepEqual(pick('/x/a.ts:12-20'), [{ filePath: '/x/a.ts', line: 12 }]);
  assert.deepEqual(pick('../notes/a.md#L15'), [{ filePath: '../notes/a.md', line: 15 }]);
  // A range used to prevent the path from matching at all.
  for (const suffix of ['#L178-L179', '#L178-179']) {
    assert.deepEqual(pick('path/terminal.html' + suffix), [{ filePath: 'path/terminal.html', line: 178 }]);
  }
  assert.deepEqual(pick('src/a.ts(7,3)'), [{ filePath: 'src/a.ts', line: 7 }]);
  assert.deepEqual(pick('src/a.ts:0'), [{ filePath: 'src/a.ts', line: null }]);
  assert.deepEqual(pick('reports/a.md'), [{ filePath: 'reports/a.md', line: null }]);
});

// Bug it catches (#4501): burst OSC 52 frames wrote synchronously instead of coalescing per microtask
// to the latest valid payload, or dropped empty clears / let trailing invalid frames overwrite it.
test('OSC 52 coalesces same-microtask frames to latest valid payload and preserves empty clears', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    env.fireTimers();
    const term = env.terms[0];
    const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');

    term.triggerOsc(52, 'c;' + b64('first'));
    term.triggerOsc(52, 'c;' + b64('second'));
    term.triggerOsc(52, 'c;not!base64');
    term.triggerOsc(52, 'c;?');
    assert.deepEqual(env.clipboardWrites, [], 'writes must be deferred until the microtask flushes');
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['second']);

    term.triggerOsc(52, 'c;' + b64('clear-me'));
    term.triggerOsc(52, 'c;');
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['second', '']);

    term.triggerOsc(52, 'c;' + b64('after-dispose'));
    adapter.dispose();
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['second', ''], 'dispose must cancel any queued microtask write');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4501): initial attach and reconnect redraws clobbered the clipboard with OSC 52,
// or suppression leaked timers or swallowed repeated intentional copies after settling.
test('OSC 52 suppresses initial attach and reconnect redraws while allowing repeated copies after settling', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');

    term.triggerOsc(52, 'c;' + b64('initial-redraw'));
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, [], 'initial attach must suppress OSC 52 writes');

    env.fireTimers();
    term.triggerOsc(52, 'c;' + b64('settled-copy'));
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['settled-copy']);

    term.triggerOsc(52, 'c;' + b64('pre-reconnect-queued'));
    adapter.beginAttach();
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['settled-copy'], 'beginAttach must cancel unflushed pre-reconnect writes');

    term.triggerOsc(52, 'c;' + b64('reconnect-redraw'));
    adapter.beginAttach();
    assert.equal(env.timers.size, 1, 'repeated beginAttach must replace the active suppression timer');
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['settled-copy'], 'reconnect redraw must suppress OSC 52 writes');

    env.fireTimers();
    term.triggerOsc(52, 'c;' + b64('repeat-me'));
    await Promise.resolve();
    term.triggerOsc(52, 'c;' + b64('repeat-me'));
    await Promise.resolve();
    assert.deepEqual(env.clipboardWrites, ['settled-copy', 'repeat-me', 'repeat-me']);

    adapter.beginAttach();
    assert.equal(env.timers.size, 1);
    adapter.dispose();
    assert.equal(env.timers.size, 0, 'dispose must clear any active OSC 52 suppression timer');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4501): a single shared Kitty stack let alternate-screen TUIs corrupt main-screen
// Shift+Enter encoding across DEC private modes 47/1047/1049, RIS (ESC c), and DECSTR (CSI ! p).
test('Kitty keyboard stacks are isolated per screen across ?47/?1047/?1049 and cleared on RIS and DECSTR', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    const shiftEnter = () => {
      inputs.length = 0;
      term.customKeyHandler({
        type: 'keydown', key: 'Enter',
        shiftKey: true, ctrlKey: false, altKey: false, metaKey: false, isComposing: false,
        preventDefault() {},
      });
      return inputs[0];
    };

    // Main starts legacy; alt pushes Kitty flags; exiting via ?1049l, RIS, or DECSTR restores legacy.
    assert.equal(shiftEnter(), `${ESC}\r`);
    for (const exit of [
      () => term.triggerCsi('?', 'l', [1049]),
      () => term.triggerEsc('c'),
      () => term.triggerCsi(undefined, 'p', [], '!'),
    ]) {
      term.triggerCsi('?', 'h', [1049]);
      term.triggerCsi('>', 'u', [1]);
      assert.equal(shiftEnter(), `${ESC}[13;2u`);
      exit();
      assert.equal(shiftEnter(), `${ESC}\r`);
    }
    term.triggerCsi('?', 'l', [1049]);

    // Main pushes Kitty flag 1; ?47, ?1047, and ?1049 each switch to the separate alt stack.
    term.triggerCsi('>', 'u', [1]);
    assert.equal(shiftEnter(), `${ESC}[13;2u`);
    for (const mode of [47, 1047, 1049]) {
      term.triggerCsi('?', 'h', [mode]);
      assert.equal(shiftEnter(), `${ESC}\r`, `entering ?${mode}h must expose empty alt stack`);
      term.triggerCsi('?', 'l', [1]);
      assert.equal(shiftEnter(), `${ESC}\r`, 'non-alt DEC private mode ?1l must not leave alt screen');
      term.triggerCsi('?', 'l', [mode]);
      assert.equal(shiftEnter(), `${ESC}[13;2u`, `exiting ?${mode}l must restore main stack`);
    }

    // Multi-param ?1;1049h enters alt; DECSTR clears active alt stack and modifyOtherKeys without wiping main.
    term.triggerCsi('?', 'h', [1, 1049]);
    term.triggerCsi('>', 'u', [2]);
    term.triggerCsi('>', 'm', [4, 2]);
    assert.equal(shiftEnter(), `${ESC}[13;2u`);
    term.triggerCsi(undefined, 'p', [], '!');
    assert.equal(shiftEnter(), `${ESC}\r`, 'DECSTR must clear active alt Kitty stack and modifyOtherKeys');
    term.triggerCsi('?', 'l', [1049]);
    assert.equal(shiftEnter(), `${ESC}[13;2u`, 'main Kitty stack must survive alt-screen DECSTR');

    // RIS from alt clears alt stack and modifyOtherKeys and restores the main screen stack.
    term.triggerCsi('?', 'h', [1049]);
    term.triggerCsi('>', 'u', [4]);
    term.triggerCsi('>', 'm', [4, 2]);
    assert.equal(shiftEnter(), `${ESC}[13;2u`);
    term.triggerEsc('c');
    assert.equal(shiftEnter(), `${ESC}[13;2u`, 'RIS from alt must restore main Kitty stack');
    term.triggerCsi('?', 'h', [1049]);
    assert.equal(shiftEnter(), `${ESC}\r`, 'RIS must have cleared alt stack and modifyOtherKeys');
    term.triggerCsi('?', 'l', [1049]);

    // RIS on main clears main stack and modifyOtherKeys.
    term.triggerCsi('>', 'm', [4, 2]);
    term.triggerEsc('c');
    assert.equal(shiftEnter(), `${ESC}\r`);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4501): custom parser handlers for ?1049, DECSTR, or RIS returning true would block
// vendored xterm.js built-in buffer switching or reset behavior.
test('real vendored xterm.js runs built-in ?1049, DECSTR, and RIS alongside per-screen Kitty tracking', async () => {
  const env = makeRealXtermEnv();
  const { window, host } = env;
  try {
    let realTerm = null;
    class CapturingTerminal extends window.Terminal {
      constructor(opts) { super(opts); realTerm = this; }
    }
    const adapter = window.CT_TERM.createTermAdapter({
      win: window, doc: window.document, Terminal: CapturingTerminal,
    });
    await adapter.mount(host, { cols: 40, rows: 10 });
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    const writeSeq = (seq) => new Promise((resolve) => { adapter.write(seq, resolve); });
    const shiftEnter = () => {
      inputs.length = 0;
      const ev = new window.KeyboardEvent('keydown', { key: 'Enter', shiftKey: true, cancelable: true });
      host.querySelector('textarea').dispatchEvent(ev);
      return inputs[0];
    };

    // Main pushes Kitty flag 1; ?1049h enters alt (empty stack); DECSTR clears alt stack without leaving alt.
    await writeSeq(`${ESC}[>1u${ESC}[?1049h`);
    assert.equal(realTerm.buffer.active.type, 'alternate', '?1049h handler must return false so xterm switches buffer');
    assert.equal(shiftEnter(), `${ESC}\r`);
    await writeSeq(`${ESC}[>2u${ESC}[!p`);
    assert.equal(realTerm.buffer.active.type, 'alternate', 'DECSTR must stay on alternate buffer');
    assert.equal(shiftEnter(), `${ESC}\r`);
    await writeSeq(`${ESC}[?1049l`);
    assert.equal(realTerm.buffer.active.type, 'normal', '?1049l handler must return false so xterm restores normal buffer');
    assert.equal(shiftEnter(), `${ESC}[13;2u`);

    // RIS from alt clears alt stack and restores main Kitty stack.
    await writeSeq(`${ESC}[?1049h${ESC}[>2u`);
    assert.equal(realTerm.buffer.active.type, 'alternate');
    assert.equal(shiftEnter(), `${ESC}[13;2u`);
    await writeSeq(`${ESC}c`);
    assert.equal(realTerm.buffer.active.type, 'normal', 'RIS handler must return false so xterm runs fullReset');
    assert.equal(shiftEnter(), `${ESC}[13;2u`);

    // Re-entering alt confirms RIS cleared the alt stack; RIS on main clears the main stack.
    await writeSeq(`${ESC}[?1049h`);
    assert.equal(realTerm.buffer.active.type, 'alternate');
    assert.equal(shiftEnter(), `${ESC}\r`);
    await writeSeq(`${ESC}[?1049l${ESC}c`);
    assert.equal(realTerm.buffer.active.type, 'normal');
    assert.equal(shiftEnter(), `${ESC}\r`);

    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4505): resolveSessionAgentStatus collapsed done to idle and dropped note/doneAt/paneCount metadata.
test('CT_TERM_STATUS preserves done state, sanitizes 80-char action notes, and keeps multi-pane fields', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-term-status.js', import.meta.url), 'utf8'), { window });
  const S = window.CT_TERM_STATUS;
  const fromHook = plain(S.resolveSessionAgentStatus({
    id: 's1',
    dead: false,
    agentState: 'done',
    agentDoneAt: '2026-12-29T10:00:00Z',
    agentNote: '\u001b[32mBash:\u202e npm test ' + 'x'.repeat(90),
    paneCount: 3,
    agentPaneIndex: 2,
  }, null, 'idle'));
  assert.equal(fromHook.state, 'done');
  assert.equal(fromHook.doneAt, '2026-12-29T10:00:00Z');
  assert.equal(fromHook.paneCount, 3);
  assert.equal(fromHook.paneIndex, 2);
  assert.ok(fromHook.note.startsWith('Bash: npm test '));
  assert.equal(fromHook.note.length, 80);
  const fromLive = plain(S.resolveSessionAgentStatus(
    { id: 's2', dead: false, agentState: 'idle' },
    { programStatus: { state: 'done', label: 'turn finished' }, programDoneAt: '2026-12-29T10:01:00Z' },
    'connected',
  ));
  assert.equal(fromLive.state, 'done');
  assert.equal(fromLive.doneAt, '2026-12-29T10:01:00Z');
});

// Bug it catches (#4762): while another pane worked, a turn that the program reported as done said "Finished turn" for good.
test('a reported finished turn in a split session shows the state of the other pane after the minute', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-term-status.js', import.meta.url), 'utf8'), { window });
  const S = window.CT_TERM_STATUS;
  const session = { id: 's', agentState: 'working', paneCount: 2, agentDoneAt: '2026-12-29T10:00:00Z' };
  const entry = { programStatus: { state: 'done' }, programDoneAt: '2026-12-29T10:00:00Z', programWaitAt: '' };
  const at = (time, row) => {
    S.settleProgramDone(entry, row, 60, Date.parse(time));
    return plain(S.resolveSessionAgentStatus(row, entry, 'connected'));
  };
  assert.equal(at('2026-12-29T10:00:59Z', session).state, 'done');
  assert.deepEqual(at('2026-12-29T10:01:01Z', session), { state: 'working', label: '', paneCount: 2, doneAt: '2026-12-29T10:00:00Z' });
  // Another pane waits: the server's time of that wait holds, as the program here reported none.
  assert.equal('waitAt' in at('2026-12-29T10:01:01Z', { ...session, agentState: 'waiting' }), false);
  assert.equal(at('2026-12-29T10:01:01Z', { ...session, paneCount: 1 }).state, 'idle');
});

// Bug it catches: a quick new turn, done before the next poll, was taken for a late report of the turn before it, so
// "Finished turn" never showed. And the poll with the server's end took the turn's own time, which names its unread mark.
test('a reported finished turn is new when the server knew only the end of the turn before it', () => {
  const window = {};
  vm.runInNewContext(STATUS_SRC, { window });
  const S = window.CT_TERM_STATUS;
  const row = { id: 's', agentState: 'idle', agentDoneAt: '2026-12-29T10:00:00Z' };
  const entry = { programStatus: null, programDoneAt: '', programWaitAt: '' };
  const now = Date.parse('2026-12-29T10:05:00Z');
  const shown = (session) => {
    const { state, doneAt, endByServer } = S.resolveSessionAgentStatus(session, entry, 'connected');
    return [state, doneAt, endByServer];
  };
  for (const state of ['working', 'done']) {
    S.stampProgramDone(entry, row, { state }, now);
    entry.programStatus = { state };
  }
  assert.deepEqual(shown(row), ['done', '2026-12-29T10:05:00.000Z', undefined]);
  const ended = { ...row, agentDoneAt: '2026-12-29T10:03:00Z' };
  S.settleProgramDone(entry, ended, 60, now + 5000);
  assert.deepEqual(shown(ended), ['idle', '2026-12-29T10:05:00.000Z', true]);
});

// Bug it catches (#4762): a page hidden for over a minute sees a quick turn first as idle, and the sent message stayed
// pending for good, as only the state done ended it. An old turn's end must not end it.
test('a sent message ends with a turn that the page first sees as idle, not with the turn before it', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/terminal-chat-pending.js', import.meta.url), 'utf8'), { window });
  const sent = { accepted: true, sendState: 'confirmed', sawWorking: false, acceptedDoneAt: '2026-12-29T10:00:00Z', expireAfterPoll: false };
  const chat = { pending: [sent], pollSeq: 1 };
  const mark = (doneAt) => window.DASH_TERM_CHAT_PENDING.markPendingTurnState(chat, { working: false, settled: true, doneAt });
  assert.equal(mark('2026-12-29T10:00:00Z'), false);
  assert.equal(mark('2026-12-29T10:05:00Z'), true);
});

// Bug it catches (#4551): right-button mousedown/mouseup reached vendored xterm.js while mouse reporting
// was on, sending SGR button-2 bytes to tmux and opening tmux's own menu alongside the page menu.
test('real vendored xterm.js with terminal-context sends zero bytes on right-click and keeps left, middle, wheel, and selection', async () => {
  const env = makeRealXtermEnv({ scripts: [TERMINAL_UI_SRC, TERMINAL_PANES_SRC, TERMINAL_CONTEXT_SRC, TERMINAL_PASTE_SRC] });
  const { window, doc, host } = env;
  try {
    const paneHost = doc.createElement('div');
    paneHost.id = 'pane-host';
    const pane = doc.createElement('section');
    pane.className = 'pane';
    pane.dataset.sessionId = 's-m1';
    pane.appendChild(host);
    paneHost.appendChild(pane);
    const menu = doc.createElement('div');
    menu.id = 'term-ctx-menu';
    menu.hidden = true;
    const item = doc.createElement('button');
    item.id = 'ctx-copy-sel';
    item.setAttribute('role', 'menuitem');
    menu.appendChild(item);
    doc.body.append(paneHost, menu);

    let realTerm = null;
    window.Terminal = class extends window.Terminal {
      constructor(opts) { super(opts); realTerm = this; }
    };
    const copies = [];
    const notices = [];
    Object.defineProperty(window.navigator, 'clipboard', {
      value: { writeText: async (text) => { copies.push(text); } }, configurable: true,
    });
    const inputs = [];
    window.DASH_TERM_WS = {
      initEntryPassive: () => true,
      sendWsJson: (_, msg) => inputs.push(msg.data),
    };
    const entry = { id: 's-m1', canvas: host, cols: 40, rows: 10, disposed: false, status: 'exited' };
    const state = {
      unlocked: true,
      openModal: null,
      activeId: 's-m1',
      splitIds: null,
      sessions: [{ id: 's-m1', attachCommand: 'tmux attach -t s-m1' }],
      tabs: new Map([[entry.id, entry]]),
    };
    const panes = window.DASH_TERM_PANES.createTermPanes({
      state,
      actions: {
        getWsCtx: () => ({}),
        getTermChrome: () => ({ mountOptions: () => ({}), bindProgramStatus() {}, syncAdapterTheme() {} }),
        getTermUi: () => ({
          desiredInputMode: () => 'normal', applyCtrlModifier: (data) => data,
          isKeyboardOpen: () => false, handleTextareaBlur() {},
        }),
        setEntryError: (_, message) => assert.fail(message),
        showNotice: (text) => notices.push(text),
      },
    });
    assert.equal(await panes.ensureMounted(entry), true);
    const { adapter } = entry;
    const ctxMenu = window.DASH_TERM_CONTEXT.createTermContextMenu({
      els: Object.assign({ paneHost }, window.DASH_TERM_CONTEXT.collectContextEls((id) => doc.getElementById(id))),
      state,
      actions: {
        isHistoryOpen: () => false,
        isPulseSheetOpen: () => false,
        closeMenus() {},
        focusSplitPane() {},
        focusQuiet: (el) => el.focus(),
        focusEntry: () => adapter.focus(),
        shouldFocusTerminal: () => true,
        pasteClipboard() {},
        copySessionId() {},
        copyAttachCommand() {},
        showNotice() {},
      },
    });

    const { screen } = setMouseMetrics(realTerm);

    const writeSeq = (seq) => new Promise((resolve) => { adapter.write(seq, resolve); });
    await writeSeq(`https://example.com\r\nhello world${ESC}[?1000h${ESC}[?1006h`);
    assert.equal(realTerm._core.coreMouseService.areMouseEventsActive, true);

    const tip = doc.querySelector('.term-link-tip');
    assert.ok(tip, 'expected link tooltip element');
    const hoverLink = () => screen.dispatchEvent(new window.MouseEvent('mousemove', {
      bubbles: true, cancelable: true, clientX: 20, clientY: 5, buttons: 0,
    }));

    const mouse = (type, button, extra = {}) => screen.dispatchEvent(new window.MouseEvent(type, {
      bubbles: true, cancelable: true, button, clientX: 20, clientY: 20,
      buttons: type === 'mouseup' ? 0 : (button === 0 ? 1 : (button === 1 ? 4 : 2)),
      ...extra,
    }));

    // Right-click over a hovered link hides the tooltip, sends zero bytes, and opens only the page menu; Escape closes it.
    hoverLink();
    assert.equal(tip.hidden, false, 'link tooltip must open on hover');
    inputs.length = 0;
    mouse('mousedown', 2, { clientY: 5 });
    mouse('mouseup', 2, { clientY: 5 });
    mouse('contextmenu', 2, { clientY: 5 });
    assert.equal(tip.hidden, true, 'right-click must hide link tooltip even when #pane-host blocks mousedown');
    assert.deepEqual(inputs, [], 'right-button press and release must send zero bytes');
    assert.equal(menu.hidden, false, 'page context menu must open');
    assert.equal(ctxMenu.handleEscape(), true, 'Escape must close page context menu');
    assert.equal(menu.hidden, true);

    // Shift+Right-click over a hovered link hides the tooltip, sends zero bytes, and leaves contextmenu unprevented.
    hoverLink();
    assert.equal(tip.hidden, false, 'link tooltip must reopen on hover');
    inputs.length = 0;
    mouse('mousedown', 2, { clientY: 5, shiftKey: true });
    mouse('mouseup', 2, { clientY: 5, shiftKey: true });
    const shiftCtx = new window.MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: 20, clientY: 5, shiftKey: true });
    screen.dispatchEvent(shiftCtx);
    assert.equal(tip.hidden, true, 'Shift+Right-click must hide link tooltip');
    assert.deepEqual(inputs, [], 'Shift+Right-click must send zero bytes');
    assert.equal(shiftCtx.defaultPrevented, false);
    assert.equal(menu.hidden, true);

    // Left-button press and release still send SGR mouse report bytes.
    inputs.length = 0;
    mouse('mousedown', 0);
    mouse('mouseup', 0);
    assert.ok(inputs.some((s) => s.startsWith(`${ESC}[<0;`) && s.endsWith('M')), `expected left press SGR report, got ${JSON.stringify(inputs)}`);
    assert.ok(inputs.some((s) => s.startsWith(`${ESC}[<0;`) && s.endsWith('m')), `expected left release SGR report, got ${JSON.stringify(inputs)}`);

    // Middle-button press and release still send SGR button-1 bytes.
    inputs.length = 0;
    mouse('mousedown', 1);
    mouse('mouseup', 1);
    assert.ok(inputs.some((s) => s.startsWith(`${ESC}[<1;`) && s.endsWith('M')), `expected middle press SGR report, got ${JSON.stringify(inputs)}`);
    assert.ok(inputs.some((s) => s.startsWith(`${ESC}[<1;`) && s.endsWith('m')), `expected middle release SGR report, got ${JSON.stringify(inputs)}`);

    // Wheel still sends SGR wheel event bytes.
    inputs.length = 0;
    screen.dispatchEvent(new window.WheelEvent('wheel', { bubbles: true, cancelable: true, clientX: 20, clientY: 20, deltaY: -120 }));
    assert.ok(inputs.some((s) => s.startsWith(`${ESC}[<64;`) && s.endsWith('M')), `expected wheel SGR report, got ${JSON.stringify(inputs)}`);

    // In any-event mode a plain drag used to send mouse bytes and never copy.
    await writeSeq(`\r\nselect this${ESC}[?1003h`);
    const drag = () => {
      mouse('mousedown', 0, { clientX: 4, clientY: 36 });
      mouse('mousemove', 0, { clientX: 36, clientY: 36 });
      mouse('mousemove', 0, { clientX: 84, clientY: 36 });
      assert.deepEqual(copies, [], 'do not copy before release');
      mouse('mouseup', 0, { clientX: 84, clientY: 36 });
    };
    inputs.length = 0;
    drag();
    assert.deepEqual(inputs, ['0;1;3M', '32;5;3M', '32;11;3M', '0;11;3m'].map((s) => `${ESC}[<${s}`));
    assert.deepEqual(copies, []);
    adapter.applyPrefs({ copyOnSelect: true });
    inputs.length = 0;
    drag();
    assert.deepEqual(inputs, [], 'no part of the drag reaches the program');
    assert.deepEqual(copies, ['select this']);
    mouse('mousedown', 0);
    mouse('mousemove', 0, { clientX: 21 });
    assert.deepEqual(inputs, [], 'hold the press within one cell');
    mouse('mouseup', 0);
    assert.deepEqual(inputs, [`${ESC}[<0;3;2M`, `${ESC}[<0;3;2m`]);
    assert.deepEqual(copies, ['select this']);
    copies.length = 0;
    // Only the same active, open tab may show a late clipboard failure, even after its PTY exits.
    async function refuseCopy(change, reason) {
      let refuse;
      window.navigator.clipboard.writeText = () => new Promise((_, reject) => { refuse = reject; });
      drag();
      change();
      refuse(new Error('Clipboard access denied'));
      await new Promise((resolve) => setImmediate(resolve));
      if (reason) assert.deepEqual(notices, [], reason);
    }
    await refuseCopy(() => { state.activeId = 's-m2'; }, 'switched tabs');
    state.activeId = entry.id;
    await refuseCopy(() => { state.unlocked = false; }, 'locked');
    state.unlocked = true;
    await refuseCopy(() => { state.unloading = true; }, 'unloading');
    state.unloading = false;
    await refuseCopy(() => { entry.disposed = true; }, 'closed');
    entry.disposed = false;
    await refuseCopy(() => { state.tabs.set(entry.id, { ...entry }); }, 'replaced tab');
    state.tabs.set(entry.id, entry);
    await refuseCopy(() => {});
    assert.deepEqual(notices, [window.DASH_TERM_PASTE.COPY_FAIL_NOTICE], 'clipboard failure remains visible after exit');
    adapter.applyPrefs({ copyOnSelect: false });

    // With mouse reporting off, text selection still works.
    await writeSeq(`${ESC}[?1003l${ESC}[?1000l${ESC}[?1006l`);
    assert.equal(realTerm._core.coreMouseService.areMouseEventsActive, false);
    adapter.selectAll();
    assert.ok(adapter.getSelection().includes('hello world'));

    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4514 slice 1): covering a pane with Chat either kept WebGL attached or reused
// hiddenPaused so write() ACK callbacks stalled, and viewMode prefs were stripped on write while old chatByCli survived.
test('setSurfaceHidden parks WebGL immediately without stalling write callbacks and view prefs persist', async () => {
  const env = makeEnv();
  try {
    const webgls = [];
    const WebglAddon = makeSpyWebglClass(webgls);
    const adapter = env.makeAdapter({ WebglAddon });
    await adapter.mount(env.host);
    assert.equal(adapter.renderer, 'webgl');

    adapter.setSurfaceHidden(true);
    assert.equal(adapter.renderer, 'dom', 'Chat cover immediately parks WebGL');
    assert.equal(webgls[0].disposeCalls, 1);

    let acked = 0;
    const term = env.terms[0];
    adapter.write('output while chat is open', () => { acked += 1; });
    assert.equal(term.writes.length, 1, 'xterm parsing continues while Chat covers pane');
    assert.equal(acked, 1, 'write callback fires immediately so ACK draining never stalls');

    adapter.setSurfaceHidden(false);
    assert.equal(adapter.renderer, 'webgl', 'switching back restores WebGL immediately');
    assert.equal(webgls.length, 2);

    const store = new Map();
    const fakeWin = {
      localStorage: {
        getItem: (k) => (store.has(k) ? store.get(k) : null),
        setItem: (k, v) => { store.set(k, String(v)); },
      },
    };
    const prefsApi = env.window.CT_TERM_PREFS;
    fakeWin.localStorage.setItem(prefsApi.PREFS_STORE_KEY, JSON.stringify({
      viewMode: 'terminal',
      chatByCli: { claude: 'chat', codex: 'chat' },
    }));
    assert.equal(prefsApi.readPrefs(fakeWin).viewMode, 'terminal');
    assert.equal('chatByCli' in prefsApi.readPrefs(fakeWin), false);
    const saved = prefsApi.writePrefs(fakeWin, { viewMode: 'chat' });
    assert.equal(saved.viewMode, 'chat');
    assert.equal('chatByCli' in saved, false);
    assert.equal('chatByCli' in JSON.parse(fakeWin.localStorage.getItem(prefsApi.PREFS_STORE_KEY)), false);
    assert.equal(prefsApi.readPrefs(fakeWin).viewMode, 'chat');
    adapter.dispose();

    // Bug E7: mounting directly with surfaceHidden: true must never allocate (or evict) a WebGL context.
    const hiddenWebgls = [];
    const hiddenAdapter = env.makeAdapter({ WebglAddon: makeSpyWebglClass(hiddenWebgls) });
    await hiddenAdapter.mount(env.host, { webgl: true, visible: true, surfaceHidden: true });
    assert.equal(hiddenAdapter.renderer, 'dom');
    assert.equal(hiddenWebgls.length, 0, 'mount with surfaceHidden must skip initial WebGL allocation');
    hiddenAdapter.setSurfaceHidden(false);
    assert.equal(hiddenAdapter.renderer, 'webgl');
    assert.equal(hiddenWebgls.length, 1, 'revealing from Chat attaches WebGL once');
    hiddenAdapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (self-heals h358e18a0ff07): mountAdapter() called TERM_WEBGL.init() before attachVisibility() set
// state.hiddenPaused, so a terminal mounted in a hidden browser tab allocated a WebGL context immediately.
test('mountAdapter skips WebGL allocation when document starts hidden and attaches on reveal', async () => {
  const env = makeEnv({ visibility: 'hidden' });
  try {
    const webgls = [];
    const adapter = env.makeAdapter({ WebglAddon: makeSpyWebglClass(webgls) });
    await adapter.mount(env.host);
    assert.equal(adapter.renderer, 'dom');
    assert.equal(webgls.length, 0, 'hidden tab must not allocate WebGL on mount');

    env.setVisibility('visible');
    assert.equal(adapter.renderer, 'webgl');
    assert.equal(webgls.length, 1, 'reveal allocates WebGL once');
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4546 D3/D4, E2): CT_TERM adapter did not expose cursor metrics, cursor/scroll/latest
// listeners, or scrollToBottom, or left listeners registered after dispose().
test('CT_TERM exposes cursor metrics, cursor/scroll listeners, and scrollToBottom and clears listeners on dispose', async () => {
  const env = makeRealXtermEnv();
  const { window, host } = env;
  try {
    let realTerm = null;
    const hookSubs = [];
    const hookCallbacks = [];
    class CapturingTerminal extends window.Terminal {
      constructor(opts) {
        super(opts);
        realTerm = this;
        for (const hook of ['onCursorMove', 'onRender', 'onWriteParsed', 'onScroll']) {
          const orig = this[hook];
          if (typeof orig !== 'function') continue;
          Object.defineProperty(this, hook, {
            configurable: true,
            value: (cb) => {
              hookCallbacks.push(cb);
              const sub = orig.call(this, cb);
              const rec = { hook, disposed: false };
              hookSubs.push(rec);
              return { dispose: () => { rec.disposed = true; sub?.dispose?.(); } };
            },
          });
        }
      }
    }
    const adapter = window.CT_TERM.createTermAdapter({
      win: window, doc: window.document, Terminal: CapturingTerminal,
    });
    await adapter.mount(host, { cols: 40, rows: 12 });
    let cursorHits = 0;
    let scrollHits = 0;
    let latestHits = 0;
    const cursorCb = () => { cursorHits += 1; };
    const scrollCb = () => { scrollHits += 1; };
    const latestCb = () => { latestHits += 1; };
    const listenerSets = new Map();
    const origAdd = window.Set.prototype.add;
    window.Set.prototype.add = function patchedAdd(val) {
      if (val === cursorCb || val === scrollCb || val === latestCb) listenerSets.set(val, this);
      return origAdd.call(this, val);
    };
    try {
      adapter.onCursorChange(cursorCb);
      adapter.onScroll(scrollCb);
      adapter.onLatest(latestCb);
    } finally {
      window.Set.prototype.add = origAdd;
    }
    assert.equal(listenerSets.size, 3, 'cursor, scroll, and latest listeners must register in their sets');

    await new Promise((resolve) => { adapter.write('hello\r\nworld', resolve); });
    const metrics = adapter.getCursorMetrics();
    assert.equal(metrics.cols, 40);
    assert.equal(metrics.rows, 12);
    assert.equal(metrics.row, 1);
    assert.equal(metrics.col, 5);
    assert.ok(cursorHits > 0);

    const extraLines = Array.from({ length: 20 }, (_, i) => `\r\nline ${i}`).join('');
    await new Promise((resolve) => { adapter.write(extraLines, resolve); });
    realTerm.scrollLines(-2);
    assert.ok(scrollHits > 0, 'onScroll must fire when the terminal scrolls');

    let scrolled = 0;
    realTerm.scrollToBottom = () => { scrolled += 1; };
    adapter.scrollToBottom();
    assert.equal(scrolled, 1);

    const cursorBeforeDispose = cursorHits;
    const scrollBeforeDispose = scrollHits;
    adapter.dispose();
    assert.equal(adapter.getCursorMetrics(), null);
    for (const [label, cb] of [['cursor', cursorCb], ['scroll', scrollCb], ['latest', latestCb]]) {
      assert.equal(listenerSets.get(cb).size, 0, `${label} listener set must be cleared on dispose`);
    }
    const scrollSub = hookSubs.find((s) => s.hook === 'onScroll');
    assert.ok(scrollSub && scrollSub.disposed, 'onScroll terminal subscription must be disposed');
    for (const cb of hookCallbacks) cb();
    assert.equal(cursorHits, cursorBeforeDispose);
    assert.equal(scrollHits, scrollBeforeDispose);
    assert.equal(latestHits, 0);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4566): while hidden or in Chat, five replaced sockets left tmux DA/DECRQM queries
// inside xterm.js's async WriteBuffer so all six sets of replies fired on the sixth socket, or
// replay writes ({ suppressReplies: true }) emitted replies.
test('drops xterm-buffered replies from earlier sockets and from suppressReplies writes', async () => {
  const env = makeRealXtermEnv();
  const { window } = env;
  try {
    let mountedTerm = null;
    class SpyTerminal extends window.Terminal {
      constructor(options) {
        super(options);
        mountedTerm = this;
      }
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: window.document, Terminal: SpyTerminal });
    const replies = [];
    const inputs = [];
    adapter.onTermReply((d) => replies.push(d));
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(window.document.getElementById('host'), {
      cols: 80,
      rows: 24,
      surfaceHidden: true,
    });
    const queries = `${ESC}[c${ESC}[>c${ESC}[?2026$p`;
    const enc = new TextEncoder();
    const waitParsed = () => new Promise((resolve) => {
      const sub = mountedTerm.onWriteParsed(() => {
        if (mountedTerm._core._writeBuffer._writeBuffer.length === 0) {
          sub.dispose();
          resolve();
        }
      });
    });

    const parsedAll = waitParsed();
    for (let i = 0; i < 5; i += 1) {
      adapter.beginAttach();
      adapter.write(enc.encode(queries));
    }
    const currentGen = adapter.beginAttach();
    assert.equal(currentGen, 6);
    adapter.write(enc.encode(queries));
    await parsedAll;

    assert.equal(replies.length, 3, 'only the sixth socket queries should emit replies');
    assert.match(replies[0], /^\u001b\[\?[0-9;]+c$/);
    assert.match(replies[1], /^\u001b\[>[0-9;]+c$/);
    assert.match(replies[2], /^\u001b\[\?2026;[0-4]\$y$/);
    assert.deepEqual(inputs, []);

    // A later query on the same present socket still gets its answer (no count limit or text filter).
    const parsedSame = waitParsed();
    adapter.write(enc.encode(queries));
    await parsedSame;
    assert.equal(replies.length, 6);

    // Exited-session / replay output suppresses replies even on the present generation.
    const parsedReplay = waitParsed();
    adapter.write(enc.encode(queries), undefined, { suppressReplies: true });
    await parsedReplay;
    assert.equal(replies.length, 6);

    // Typed and pasted reply-like text on the current socket is never dropped.
    assert.equal(adapter.paste('?62;4;9;22c'), true);
    assert.deepEqual(inputs, ['?62;4;9;22c']);

    const origAction = mountedTerm._core._writeBuffer._action;
    adapter.dispose();
    assert.notEqual(mountedTerm._core._writeBuffer._action, origAction, 'dispose must restore xterm WriteBuffer._action');
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4566): beginAttach did not drop queued output from earlier sockets, left backpressure
// stuck, fired stale in-flight onDone callbacks, or dropped user input during a stale write.
test('beginAttach drops stale queued output, clears backpressure, skips stale onDone, and keeps user input', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const inputs = [];
    const replies = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));
    await adapter.mount(env.host);
    const term = env.terms[0];

    // Queue 272 KiB (above 256 KiB high-water) while paused on generation 1.
    assert.equal(adapter.beginAttach(), 1);
    adapter.pause();
    let staleQueuedDone = 0;
    assert.equal(adapter.write(new Uint8Array(272 * 1024), () => { staleQueuedDone += 1; }), false);
    assert.deepEqual(bp, [true]);

    // Replacing the socket drops the queued chunks and relieves backpressure immediately.
    assert.equal(adapter.beginAttach(), 2);
    assert.deepEqual(bp, [true, false]);
    adapter.resume();
    assert.equal(term.writes.length, 0, 'dropped chunks from generation 1 must never reach term.write');
    assert.equal(staleQueuedDone, 0);

    // An in-flight chunk from generation 2 settles pendingBytes after gen 3 starts, without calling stale onDone.
    let inFlightDone = 0;
    adapter.write(new Uint8Array(16 * 1024), () => { inFlightDone += 1; });
    assert.equal(term.writeCallbacks.length, 1);
    assert.equal(adapter.beginAttach(), 3);
    term.writeCallbacks.shift()();
    assert.equal(inFlightDone, 0);

    // Sync reply emitted during a stale write is dropped, while user input during that write is kept.
    term.writeReply = `${ESC}[?1;2c`;
    adapter.write(new Uint8Array(20 * 1024), undefined, { suppressReplies: true });
    assert.deepEqual(replies, []);
    term.writeReply = null;
    term.emitUserInput('typed-during-reconnect');
    assert.deepEqual(inputs, ['typed-during-reconnect']);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

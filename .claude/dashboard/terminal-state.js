// SPDX-License-Identifier: Apache-2.0
// Single-source state transitions for /terminal entry connection status and active tab switching.
(() => {
  'use strict';

  // Keep backoff across WebSocket errors and tab switches until the connection opens.
  const STATUS_RESETS = Object.freeze({
    idle: Object.freeze({ errorMessage: '', programStatus: null }),
    connecting: Object.freeze({ errorMessage: '', programStatus: null }),
    connected: Object.freeze({ errorMessage: '', programStatus: null, reconnectAttempts: 0, lastCloseCode: null }),
    disconnected: Object.freeze({ errorMessage: '', programStatus: null, reconnectAttempts: 0, lastCloseCode: null }),
    exited: Object.freeze({ errorMessage: '', programStatus: null, reconnectAttempts: 0, lastCloseCode: null }),
    ended: Object.freeze({ errorMessage: '', programStatus: null, reconnectAttempts: 0, lastCloseCode: null }),
    error: Object.freeze({ programStatus: null }),
  });

  const ACTIVE_REASONS = Object.freeze(new Set([
    'activate',
    'focus-split',
    'remove',
    'prune',
    'split',
    'lock',
    'unload',
  ]));

  function setEntryStatus(entry, status, message) {
    if (!Object.prototype.hasOwnProperty.call(STATUS_RESETS, status)) {
      throw new Error(`Unknown terminal status: ${status}`);
    }
    if (!entry) return null;
    entry.status = status;
    Object.assign(entry, STATUS_RESETS[status]);
    if (status === 'error') {
      entry.errorMessage = typeof message === 'string' ? message : '';
    }
    return entry;
  }

  function switchActive(state, id, reason, hooks) {
    if (!ACTIVE_REASONS.has(reason)) {
      throw new Error(`Unknown active tab switch reason: ${reason}`);
    }
    const prevId = state.activeId;
    const nextId = id || null;
    if (prevId === nextId) return false;
    const quietReason = reason === 'lock' || reason === 'unload';
    if (prevId) {
      if (hooks && typeof hooks.resetTouch === 'function') hooks.resetTouch();
      if (hooks && typeof hooks.closeHistory === 'function') hooks.closeHistory(false);
      if (!quietReason && hooks && typeof hooks.clearNotice === 'function') hooks.clearNotice();
    }
    state.activeId = nextId;
    if (nextId && !quietReason && hooks && typeof hooks.saveLastSession === 'function') {
      hooks.saveLastSession(nextId);
    }
    return Boolean(nextId);
  }

  function createState() {
    const pendingOpen = window.DASH_TERM_CHROME.parseOpenParam(window.location.search);
    return {
      mode: 'off',
      enrolled: false,
      unlocked: false,
      unauth: false,
      me: null,
      meError: '',
      meLoading: false,
      policyOpening: false,
      policySaving: false,
      policyAdmins: [],
      policyAdminsError: '',
      sessions: [],
      targets: [],
      foremen: [],
      foremenError: '',
      hostError: '',
      hostAheadMs: null,
      loadError: '',
      noticeText: '',
      noticeSessionId: null,
      noticeSticky: false,
      noticeForeman: '',
      researchClis: {},
      researchModels: {},
      researchSetup: {},
      researchSetupRunning: false,
      researchSetupError: false,
      researchSetupDirty: null,
      models: {},
      efforts: {},
      activeId: null,
      splitIds: null,
      splitZoomId: null,
      railBeforeSplit: null,
      tabs: new Map(),
      clearingIds: new Set(),
      railCollapsed: false,
      railSheetOpen: false,
      openModal: null,
      modalOpener: null,
      newKind: null,
      takeoverRepo: null,
      pendingOpen,
      pendingSession: window.DASH_TERM_CHROME.parseSessionParam(window.location.search) || (pendingOpen ? null : window.DASH_TERM_CHROME.readLastSession()),
      unloading: false,
    };
  }

  // How far the Board host's clock is ahead of this browser's, from an answer that gives its time (GET /api/terms).
  function readHostTime(state, res) {
    const at = typeof res.headers?.get === 'function' && res.headers.get('X-Host-Time');
    if (at) state.hostAheadMs = Number(at) - Date.now();
    return res;
  }

  // The time of a wait that begins now, as the server stamps one: by the host's clock, in whole seconds, and never
  // before a wait of that clock that the page already knows (waitSince()). '' until the host's time is known.
  function waitStamp(state) {
    if (!Number.isFinite(state.hostAheadMs)) return '';
    const now = new Date(Date.now() + state.hostAheadMs).toISOString().replace(/\.\d+Z$/, 'Z');
    const known = state.sessions.filter((s) => s.agentState === 'waiting').map(window.CT_NOTIFY_RULES.waitSince);
    return known.reduce((at, since) => (since > at ? since : at), now);
  }

  const kindNames = { foreman: 'Foreman', 'lane-research': 'Research', 'lane-fast': 'Fast lane' };

  function phoneSessionLabel(session) {
    const { kind, cli } = session;
    if (kind === 'shell-host' || kind === 'shell-local') return 'Shell · ' + window.DASH_TERM_CHROME.railSectionTag([session]);
    return [kindNames[kind] || kind, cli === 'shell-local' ? 'local' : cli].filter(Boolean).join(' · ');
  }

  function orderedRows(state, order = state.railSave) {
    if (!order) return state.sessions;
    const rank = new Map(order.map((id, i) => [id, i]));
    return [...state.sessions].sort((a, b) => (rank.get(a.id) ?? rank.size) - (rank.get(b.id) ?? rank.size));
  }

  function groupSessionsByRepo(state) {
    const groups = new Map();
    for (const session of orderedRows(state)) {
      const key = session.repo || 'other';
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(session);
    }
    return groups;
  }

  function sessionsInRailOrder(state) {
    return [...groupSessionsByRepo(state).values()].flat();
  }

  function moveInRail(state, repo, id, target) {
    const groups = groupSessionsByRepo(state);
    const list = id ? groups.get(repo) : [...groups.keys()];
    if (!list) return;
    const from = id ? list.findIndex(s => s.id === id) : list.indexOf(repo);
    if (from < 0 || target < 0 || target >= list.length || from === target) return;
    list.splice(target, 0, list.splice(from, 1)[0]);
    const rows = id ? [...groups.values()].flat() : list.flatMap(key => groups.get(key));
    return rows.map(s => s.id);
  }

  function adjacentSession(state, step) {
    const sessions = sessionsInRailOrder(state);
    const index = sessions.findIndex(s => s.id === state.activeId);
    const start = index < 0 && step < 0 ? 0 : index;
    return sessions[(start + step + sessions.length) % sessions.length];
  }

  // What a started session must tell the user: the build machine gave no answer, or Claude Code will ask for trust.
  function startFault(session) {
    return [session?.hostFault, session?.trustFault].filter(Boolean).join(' ');
  }

  window.DASH_TERM_STATE = Object.freeze({
    createState,
    startFault,
    readHostTime,
    waitStamp,
    phoneSessionLabel,
    kindNames,
    groupSessionsByRepo,
    orderedRows,
    moveInRail,
    sessionsInRailOrder,
    adjacentSession,
    STATUS_RESETS,
    ACTIVE_REASONS,
    setEntryStatus,
    switchActive,
  });
})();

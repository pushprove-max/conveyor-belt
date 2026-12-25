// SPDX-License-Identifier: Apache-2.0
// Activity markers shared by the session rail, tabs and split panes.
(() => {
  'use strict';

  const styles = {
    idle: ['dot-ok dot-idle', 'Idle'],
    working: ['dot-info dot-working', 'Working'],
    waiting: ['dot-warn dot-waiting', 'Waiting for input'],
    error: ['dot-bad', 'Error'],
  };

  function marker(session, entry, status, fallback, container) {
    const dot = document.createElement('span');
    dot.className = fallback;
    const agent = window.CT_TERM_STATUS.resolveSessionAgentStatus(session, entry, status);
    container.classList.toggle('is-waiting', agent?.state === 'waiting');
    if (!agent) {
      container.removeAttribute('title');
      return { dot };
    }
    const [classes, word] = styles[agent.state];
    dot.className = 'dot ' + classes;
    const state = document.createElement('span');
    state.className = 'sitem-state is-' + agent.state;
    const progress = Number.isInteger(agent.progress) ? ` ${agent.progress}%` : '';
    state.textContent = word + (agent.state === 'working' ? progress : '');
    const kind = agent.kind ? ` (${agent.kind})` : '';
    const tip = word + progress + kind + (agent.label ? ': ' + agent.label : '');
    dot.title = tip;
    dot.setAttribute('aria-label', tip);
    container.title = tip;
    return { dot, state };
  }

  function subtitle(el, session, state) {
    el.textContent = window.DASH_TERM_UI.sessionCliLabel(session);
    if (state) el.append(' · ', state);
  }

  const baseTitle = document.title;

  const rules = window.CT_NOTIFY_RULES;
  const seen = new Set();
  let previous;
  let lastMessage;
  let notify;
  let sendAlert;

  function initAlerts(activateSession, showNotice) {
    if (window.DASH_TERM_CHROME.isEmbedded()) return;
    const button = document.getElementById('btn-alerts');
    const key = window.DASH_TERM_PULSE.THEME_STORE_KEY;
    button.hidden = false;

    function refresh(toggle = false) {
      try {
        const layout = JSON.parse(window.localStorage.getItem(key) ?? '{}');
        if (!layout || typeof layout !== 'object' || Array.isArray(layout)) throw new Error('Invalid Board layout.');
        if (toggle) {
          layout.notify = rules.toggleTerminal(layout.notify);
          window.localStorage.setItem(key, JSON.stringify(layout));
        }
        notify = rules.normalizePrefs(layout.notify);
        const on = notify.enabled && notify.events.terminal;
        button.classList.toggle('on', on);
        button.setAttribute('aria-pressed', String(on));
        return on;
      } catch (err) {
        showNotice('Could not ' + (toggle ? 'save' : 'read') + ' alert settings. ' + err.message);
        return false;
      }
    }

    refresh();
    window.addEventListener('storage', ev => {
      if (ev.key === key || ev.key === null) refresh();
    });
    button.addEventListener('click', async () => {
      if (!refresh(true)) return;
      if (!window.Notification) return showNotice('This browser does not support notifications.');
      try {
        if (await window.Notification.requestPermission() !== 'granted') {
          showNotice('Allow notifications in your browser to receive terminal alerts.');
        }
      } catch (err) {
        showNotice('Could not request notification permission. ' + err.message);
      }
    });
    sendAlert = event => showAlert(event, activateSession, showNotice);
  }

  function showAlert(event, activateSession, showNotice) {
    if (window.Notification?.permission !== 'granted') return;
    try {
      const alert = new window.Notification(event.title, { body: event.body, tag: event.key });
      alert.onclick = () => {
        window.DASH_FOCUS.focusWindow();
        activateSession(event.sessionId);
        alert.close?.();
      };
    } catch (err) {
      showNotice('Could not show terminal alert. ' + err.message);
    }
  }

  function syncActivity(state) {
    const sessions = state.unlocked ? state.sessions : [];
    const activity = window.CT_TERM_STATUS.sessionActivity(sessions, state.tabs);
    if (window.DASH_TERM_CHROME.isEmbedded()) {
      const message = { type: 'conveyor-term-agent-state', ...activity };
      const signature = JSON.stringify(message);
      if (signature !== lastMessage) {
        window.parent.postMessage(message, window.location.origin);
        lastMessage = signature;
      }
      return;
    }
    const { waitingCount: count, waitingSessions } = activity;
    const title = count ? `(${count} waiting) ${baseTitle}` : baseTitle;
    if (document.title !== title) document.title = title;
    const active = !document.hidden && document.hasFocus() ? state.activeId : null;
    rules.rearmTerminalSeen(waitingSessions, seen);
    const events = rules.terminalDiff(previous, waitingSessions, notify, seen, active);
    previous = state.unlocked ? waitingSessions : null;
    for (const event of events) {
      seen.add(event.key);
      sendAlert(event);
    }
  }

  function activityPoll(state, fetchJson, loadTerms, updateActivity, pollError) {
    let polling = false;

    return async function poll() {
      if (polling || state.unloading || !state.unlocked) return;
      const seq = state.loadTermsSeq;
      const current = () => seq === state.loadTermsSeq && state.unlocked && !state.unloading;
      polling = true;
      try {
        const data = await fetchJson('/api/terms?state=1');
        if (!current()) return;
        if (data.unlocked === false) return loadTerms(data);
        if (!Array.isArray(data.sessions)) throw new Error('Missing terminal sessions.');
        const rows = new Map(data.sessions.map(row => [row.id, row]));
        if (rows.size !== data.sessions.length || data.sessions.some(row => typeof row.id !== 'string' || !row.id)) {
          throw new Error('Invalid terminal session IDs.');
        }
        pollError(data.hostError || '');
        // A failed host read says nothing about which remote sessions ended.
        if (data.hostError) {
          for (const session of state.sessions) {
            if (session.id.startsWith('host-') && !rows.has(session.id)) rows.set(session.id, session);
          }
        }
        if (rows.size !== state.sessions.length || state.sessions.some(s =>
          !rows.has(s.id) || Boolean(rows.get(s.id).dead) !== Boolean(s.dead))) return loadTerms();
        updateActivity(rows);
        syncActivity(state);
      } catch (err) {
        if (!current()) return;
        pollError('Could not refresh terminal activity. ' + err.message);
      } finally {
        polling = false;
      }
    };
  }

  function watchTerms(state, fetchJson, readTerms, updateActivity, syncNotice) {
    state.loadTermsSeq = 0;
    let loading = false;
    let timer;
    const poll = activityPoll(state, fetchJson, loadTerms, updateActivity, pollError);

    function pollError(message) {
      if (message === state.pollError) return;
      state.pollError = message;
      syncNotice();
    }

    function invalidate() {
      state.loadTermsSeq += 1;
      loading = false;
    }

    function lock() {
      invalidate();
      state.unlocked = false;
      syncPolling();
    }

    async function loadTerms(locked) {
      if (state.unloading) return;
      const seq = ++state.loadTermsSeq;
      loading = true;
      try {
        await readTerms(() => seq === state.loadTermsSeq && !state.unloading, locked);
      } finally {
        if (seq === state.loadTermsSeq) loading = false;
      }
    }

    function syncPolling() {
      if (!state.unlocked || state.unloading) {
        window.clearInterval(timer);
        timer = undefined;
        pollError('');
      } else if (timer === undefined) {
        timer = window.setInterval(() => !loading && poll(), 5000);
      }
    }

    window.addEventListener('focus', () => loadTerms());
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) loadTerms();
    });
    return { loadTerms, invalidate, lock, syncPolling };
  }

  window.DASH_TERM_STATUS = Object.freeze({ marker, subtitle, initAlerts, syncActivity, watchTerms });
})();

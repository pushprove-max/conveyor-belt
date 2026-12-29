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

  function renderSwitcher({ els, state, actions }, sessionMarker) {
    const { tabList } = els;
    let button = tabList.querySelector('#term-switch');
    if (!button) {
      tabList.removeAttribute('role');
      tabList.replaceChildren(document.getElementById('phone-tabs').content.cloneNode(true));
      button = tabList.querySelector('#term-switch');
      button.addEventListener('click', actions.toggleRail);
      for (const [arrow, step] of [[tabList.firstElementChild, -1], [tabList.lastElementChild, 1]]) {
        arrow.addEventListener('click', () => actions.activateSession(window.DASH_TERM_STATE.adjacentSession(state, step).id));
      }
    }
    const { activeId, tabs } = state;
    const sessions = window.DASH_TERM_STATE.sessionsInRailOrder(state);
    const index = sessions.findIndex(s => s.id === activeId);
    const session = sessions[index];
    const waiting = window.CT_TERM_STATUS.countWaitingSessions(sessions.filter(s => s !== session), tabs);
    const place = session ? `${index + 1}/${sessions.length}` : '';
    const chip = button.querySelector('.term-wait');
    chip.hidden = !waiting;
    chip.textContent = waiting ? `${waiting} waiting` : '';
    button.querySelector('.term-place').textContent = place ? place + ' ▾' : '';
    tabList.firstElementChild.disabled = tabList.lastElementChild.disabled = sessions.length < 2;
    button.setAttribute('aria-expanded', String(state.railOpener === button));
    const title = button.querySelector('b');
    const sub = button.querySelector('small');
    const dot = button.querySelector('.dot');
    if (!session) {
      title.textContent = sessions.length ? 'Select a terminal' : 'No open terminals';
      sub.textContent = '';
      dot.hidden = true;
      button.removeAttribute('title');
      button.classList.remove('is-waiting');
      button.setAttribute('aria-label', `${title.textContent}, ${waiting} waiting`);
      return;
    }
    const marker = sessionMarker(session, tabs.get(activeId), button);
    dot.replaceWith(marker.dot);
    title.textContent = session.repo || session.label || session.id;
    sub.textContent = window.DASH_TERM_STATE.phoneSessionLabel(session) + ' · ' + (marker.word === 'Waiting for input' ? 'Waiting' : marker.word);
    button.setAttribute('aria-label', `${session.label || session.id}, ${marker.word}, ${place}, ${waiting} waiting`);
  }

  // Socket events also render the chrome. Keep the sheet's buttons mounted across those updates.
  function refreshPhoneRows(ctx, refreshMarker) {
    const { state, els } = ctx;
    const phone = state.phoneLayout;
    const key = phone && JSON.stringify([state.unlocked, state.activeId, state.foremen,
      window.DASH_TERM_STATE.sessionsInRailOrder(state).map(({ id, repo, kind, cli, host, label }) => [id, repo, kind, cli, host, label])]);
    const unchanged = phone && key === ctx.phoneRowsKey;
    ctx.phoneRowsKey = key;
    if (!unchanged) return false;
    const sessions = new Map(state.sessions.map(s => [s.id, s]));
    for (const row of els.srailList.querySelectorAll('.sitem')) {
      const session = sessions.get(row.dataset.sessionId);
      row.classList.toggle('sitem-dead', Boolean(session.dead));
      refreshMarker(row, session, state.tabs.get(session.id));
    }
    return true;
  }

  function railGrip({ state, actions }, repo, session) {
    const grip = document.createElement('button');
    const name = session ? session.label || session.id : repo;
    grip.type = 'button';
    grip.className = 'rail-grip';
    grip.dataset.railKey = session ? 'session:' + session.id : 'repo:' + repo;
    grip.setAttribute('aria-label', `Move ${name}: drag it, or press an arrow key`);
    grip.addEventListener('click', ev => ev.stopPropagation());
    const row = () => grip.closest(session ? '.sitem' : '.srail-sec');
    const peers = () => [...row().parentElement.querySelectorAll(session ? ':scope > .sitem' : ':scope > .srail-sec')];

    async function move(target) {
      const order = window.DASH_TERM_STATE.moveInRail(state, repo, session?.id, target);
      if (!order) return actions.renderChrome();
      const result = document.getElementById('rail-result');
      result.classList.remove('error');
      result.textContent = `${name} moved to place ${target + 1} of ${peers().length}.`;
      state.railSave = order;
      actions.renderChrome();
      if (state.railPosting) return;
      // One writer at a time. Later moves already include the earlier ones.
      while (state.railSave !== state.railPosting) {
        const sent = state.railSave;
        state.railPosting = sent;
        const current = () => state.railPosting === sent && state.unlocked && !state.unloading;
        try {
          await actions.postJson('/api/terms/order', { order: sent });
          if (!current()) return;
          actions.invalidate();
          state.sessions = window.DASH_TERM_STATE.orderedRows(state, sent);
        } catch (err) {
          if (!current()) return;
          result.classList.add('error');
          result.textContent = 'Could not save terminal order. ' + err.message;
          actions.showNotice(result.textContent);
          break;
        }
      }
      state.railSave = state.railPosting = null;
      actions.renderChrome();
    }

    grip.addEventListener('keydown', ev => {
      if (ev.key !== 'ArrowUp' && ev.key !== 'ArrowDown') return;
      ev.preventDefault();
      if (!state.railDrag) move(peers().indexOf(row()) + (ev.key === 'ArrowUp' ? -1 : 1));
    });
    grip.addEventListener('pointerdown', ev => {
      if (ev.button !== 0 || state.railDrag) return;
      grip.setPointerCapture(ev.pointerId);
      state.railDrag = grip;
      const moving = row();
      const items = peers();
      const from = items.indexOf(moving);
      moving.classList.add('srail-moving');
      grip.onpointermove = e => {
        if (e.pointerId === ev.pointerId) moving.style.transform = `translateY(${e.clientY - ev.clientY}px)`;
      };
      grip.onpointerup = grip.onpointercancel = grip.onlostpointercapture = e => {
        if (e.pointerId !== ev.pointerId) return;
        grip.onpointermove = grip.onpointerup = grip.onpointercancel = grip.onlostpointercapture = null;
        moving.classList.remove('srail-moving');
        moving.style.transform = '';
        if (state.railDrag !== grip) return;
        state.railDrag = null;
        if (e.type !== 'pointerup') return actions.renderChrome();
        let target = from;
        items.forEach((item, i) => {
          const rect = item.getBoundingClientRect();
          const middle = rect.top + rect.height / 2;
          if (i < from && e.clientY <= middle) target--;
          if (i > from && e.clientY >= middle) target++;
        });
        move(target);
      };
    });
    return grip;
  }

  function phoneRow(sel, close, session, marker, active) {
    const lines = document.createElement('span');
    lines.className = 'term-lines';
    const title = document.createElement('b');
    title.textContent = window.DASH_TERM_STATE.phoneSessionLabel(session);
    const sub = document.createElement('small');
    sub.className = 'sitem-sub';
    sub.textContent = marker.word;
    lines.append(title, sub);
    sel.append(marker.dot, lines);
    if (active) {
      const open = document.createElement('span');
      open.className = 'term-open';
      open.textContent = 'Open';
      sel.append(open);
    }
    close.textContent = 'End';
    close.title = 'End ' + (session.label || session.id);
    close.setAttribute('aria-label', close.title);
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
      const message = { type: 'conveyor-term-agent-state', ...activity, activeSessionId: state.activeId };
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
        if (data.hostError) rules.keepRemoteSessions(rows, state.sessions);
        if (!data.hostError && !state.railSave && data.sessions.some((s, i) => s.id !== state.sessions[i]?.id)) return loadTerms();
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
    let lastReturn = -Infinity;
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
        timer = window.setInterval(() => !document.hidden && !loading && poll(), 5000);
      }
    }

    function refreshOnReturn() {
      const now = window.performance.now();
      if (loading || now - lastReturn < 1000) return;
      lastReturn = now;
      loadTerms();
    }

    window.addEventListener('focus', refreshOnReturn);
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) refreshOnReturn();
    });
    return { loadTerms, invalidate, lock, syncPolling };
  }

  window.DASH_TERM_STATUS = Object.freeze({ marker, subtitle, renderSwitcher, refreshPhoneRows, railGrip, phoneRow, initAlerts, syncActivity, watchTerms });
})();

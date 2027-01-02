// SPDX-License-Identifier: Apache-2.0
// Activity markers shared by the session rail, tabs and split panes.
(() => {
  'use strict';

  const styles = {
    idle: ['dot-ok dot-idle', 'Idle'],
    working: ['dot-info dot-working', 'Working'],
    done: ['dot-done', 'Finished turn'],
    waiting: ['dot-warn dot-waiting', 'Waiting for input'],
    error: ['dot-bad', 'Error'],
  };

  const UNREAD_DONE_KEY = 'conveyor-terminal-unread-done-2';
  const UNREAD_DONE_MAX = 200;
  let ackedDone = readAckedDone(UNREAD_DONE_KEY);
  // The turns that the owner saw in v1.68.0 or earlier, which saved a turn's end with no pane. Nothing is added to them:
  // a new end with no pane would hide the turn of another pane that finished in the same second. One of these old ends can
  // still do that, as it does not tell which pane's turn the owner saw. To drop them would make each turn seen unread again.
  const ackedWithoutPane = readAckedDone('conveyor-terminal-unread-done-1');

  function readAckedDone(storageKey) {
    try {
      const raw = window.localStorage.getItem(storageKey);
      if (!raw) return new Set();
      const arr = JSON.parse(raw);
      return Array.isArray(arr) ? new Set(arr.filter(v => typeof v === 'string' && v).slice(-UNREAD_DONE_MAX)) : new Set();
    } catch {
      return new Set();
    }
  }

  function writeAckedDone() {
    try {
      const list = [...ackedDone].slice(-UNREAD_DONE_MAX);
      ackedDone = new Set(list);
      window.localStorage.setItem(UNREAD_DONE_KEY, JSON.stringify(list));
    } catch { /* Private storage can be unavailable. */ }
  }

  function doneKey(session, doneAt) {
    return doneAt ? `${session.id}|${doneAt}` : '';
  }

  // The marks of the server's finished turns (the end and the pane of each): a split session can have one in each pane.
  function doneTimes(session) {
    return rules.doneTurns(session).map(turn => turn.mark);
  }

  // The end of a turn that the program itself reported, which has no pane. '' when agent.doneAt is the server's.
  const programDone = (session, agent) => (agent.doneAt === session.agentDoneAt ? '' : agent.doneAt);

  // The mark stays when the finished turn becomes idle: it goes only when the owner opens the session.
  function isDoneUnread(session, agent) {
    if (!agent) return false;
    // With one pane, a time that the program reported is of the server's own turn, which can come after the owner left.
    const own = programDone(session, agent);
    const times = own && !(session.paneCount > 1) ? [own] : [own, ...doneTimes(session)];
    return times.some(at => at && !ackedDone.has(doneKey(session, at))
      && !ackedWithoutPane.has(doneKey(session, at.split('%')[0])));
  }

  function isSessionVisiblyViewed(state, sessionId) {
    if (!state || !state.unlocked || state.unloading) return false;
    if (document.hidden || document.visibilityState === 'hidden') return false;
    if (typeof document.hasFocus === 'function' && !document.hasFocus()) return false;
    if (window.DASH_TERM_UI.isHiddenViewport(window.innerWidth, window.innerHeight)) return false;
    const entry = state.tabs.get(sessionId);
    if (!entry || entry.disposed || entry.pane?.hidden) return false;
    if (!state.splitIds) return state.activeId === sessionId;
    const zoomed = state.splitZoomId && state.splitIds.includes(state.splitZoomId) ? state.splitZoomId : null;
    return zoomed ? sessionId === zoomed : state.splitIds.includes(sessionId);
  }

  function ackVisibleDone(state) {
    if (!state || !state.unlocked || state.unloading) return [];
    const acked = [];
    for (const session of state.sessions) {
      if (!isSessionVisiblyViewed(state, session.id)) continue;
      const entry = state.tabs.get(session.id);
      // The owner saw these turns in the active session, so they give no alert after the owner leaves it.
      if (session.id === state.activeId) entry.heldTurns = [];
      const eff = entry?.status === 'ended' ? 'ended' : (session.dead ? 'exited' : (entry ? entry.status : 'idle'));
      const agent = window.CT_TERM_STATUS.resolveSessionAgentStatus(session, entry, eff);
      // The program and the server can each give a time for the same turn. Both are seen, or a reconnect shows the mark
      // again. So is the turn of each pane, or the mark comes back when the pane with the newest one closes.
      const keys = agent ? [programDone(session, agent), ...doneTimes(session)].map(at => doneKey(session, at)) : [];
      const fresh = keys.filter(key => key && !ackedDone.has(key));
      if (fresh.length) {
        for (const key of fresh) ackedDone.add(key);
        acked.push(session.id);
      }
    }
    if (acked.length) writeAckedDone();
    return acked;
  }

  function liveTitleOf(session, entry) {
    const raw = entry?.liveTitle;
    if (typeof raw !== 'string' || !raw) return '';
    const clean = window.CT_TERM_STATUS.sanitizeProgramLabel(raw, 80);
    if (!clean) return '';
    const full = typeof session?.label === 'string' ? session.label.trim() : '';
    const short = session ? window.DASH_TERM_UI.sessionNameWithSubtitle(session) : '';
    return clean === full || clean === short ? '' : clean;
  }

  function panePill(agent) {
    if (!agent || !(agent.paneCount > 1)) return null;
    const pill = document.createElement('span');
    pill.className = 'pane-pill' + (agent.state === 'waiting' ? ' warn' : '');
    pill.textContent = `${agent.paneCount} panes`;
    return pill;
  }

  function unreadPip(session, agent) {
    if (!isDoneUnread(session, agent)) return null;
    const pip = document.createElement('span');
    pip.className = 'unread-pip';
    pip.title = 'Finished turn (unread)';
    pip.setAttribute('aria-label', 'Finished turn (unread)');
    return pip;
  }

  function noteEl(agent) {
    if (!agent?.note) return null;
    const el = document.createElement('span');
    el.className = 'sitem-note';
    el.textContent = agent.note;
    el.title = agent.note;
    return el;
  }

  function composeTip(base, liveTitle) {
    if (base && liveTitle) return `${base} · Live title: ${liveTitle}`;
    return base || (liveTitle ? `Live title: ${liveTitle}` : '');
  }

  function displayAgent(session, entry, status) {
    const connecting = status === 'connecting' && session.agentBackground;
    return window.CT_TERM_STATUS.resolveSessionAgentStatus(session, entry, connecting ? 'idle' : status);
  }

  function backgroundStyle(count, state) {
    if (count > 0 && (state === 'idle' || state === 'done')) {
      return ['dot-working dot-background', `${count} in background`];
    }
    return null;
  }

  function marker(session, entry, status, fallback, container) {
    const dot = document.createElement('span');
    dot.className = fallback;
    const agent = displayAgent(session, entry, status);
    const liveTitle = liveTitleOf(session, entry);
    container.classList.toggle('is-waiting', agent?.state === 'waiting');
    container.classList.toggle('is-done', agent?.state === 'done');
    if (!agent) {
      if (liveTitle) container.title = `Live title: ${liveTitle}`;
      else container.removeAttribute('title');
      return { dot, agent: null, liveTitle };
    }
    const [classes, word] = backgroundStyle(session.agentBackground, agent.state) || styles[agent.state];
    dot.className = 'dot ' + classes;
    const state = document.createElement('span');
    state.className = 'sitem-state is-' + agent.state;
    const progress = Number.isInteger(agent.progress) ? ` ${agent.progress}%` : '';
    const paneSuffix = agent.state === 'waiting' && agent.paneCount > 1 && agent.paneIndex
      ? ` (pane ${agent.paneIndex}/${agent.paneCount})` : '';
    state.textContent = word + (agent.state === 'working' ? progress : '') + paneSuffix;
    const kind = agent.kind ? ` (${agent.kind})` : '';
    const baseTip = word + progress + kind + (agent.label ? ': ' + agent.label : '') + paneSuffix;
    const tip = composeTip(baseTip, session.agentBackgroundError || liveTitle);
    dot.title = baseTip;
    dot.setAttribute('aria-label', baseTip);
    container.title = tip;
    return { dot, state, agent, liveTitle };
  }

  function subtitle(el, session, state, liveTitle) {
    el.textContent = window.DASH_TERM_UI.sessionCliLabel(session);
    if (state) el.append(' · ', state);
    if (liveTitle) {
      const span = document.createElement('span');
      span.className = 'sitem-live-title';
      span.textContent = ` · Live title: ${liveTitle}`;
      el.append(span);
    }
  }

  function syncTabTitle(el, session) {
    const sel = el.matches('.gtab') ? el.querySelector('.gtab-sel') : null;
    if (!sel) return;
    const name = session.label || session.id;
    sel.title = el.title ? `${name} · ${el.title}` : name;
    const short = sel.querySelector('.gtab-label').textContent;
    const cli = sel.querySelector('.tab-cli').textContent;
    sel.setAttribute('aria-label', [short, cli, short === name ? el.title : sel.title].filter(Boolean).join(' · '));
  }

  function fillTabExtras(sel, session, markerObj) {
    const pill = panePill(markerObj.agent);
    if (pill) sel.append(pill);
    const pip = unreadPip(session, markerObj.agent);
    if (pip) sel.append(pip);
  }

  function fillRailExtras(sel, top, sub, session, markerObj) {
    const pill = panePill(markerObj.agent);
    if (pill) top.append(pill);
    const pip = unreadPip(session, markerObj.agent);
    if (pip) top.append(pip);
    subtitle(sub, session, markerObj.state, markerObj.liveTitle);
    const note = noteEl(markerObj.agent);
    if (note) sel.append(note);
  }

  function syncElementExtras(el, session, markerObj) {
    for (const old of el.querySelectorAll('.pane-pill, .unread-pip, .sitem-note')) old.remove();
    const pill = panePill(markerObj.agent);
    const pip = unreadPip(session, markerObj.agent);
    if (el.matches('.gtab')) {
      const sel = el.querySelector('.gtab-sel');
      if (sel) {
        if (pill) sel.append(pill);
        if (pip) sel.append(pip);
      }
      return;
    }
    const top = el.querySelector('.sitem-top');
    const sel = el.querySelector('.sitem-sel');
    if (!top) return;
    if (pill) top.append(pill);
    if (pip) top.append(pip);
    const note = noteEl(markerObj.agent);
    if (sel && note) sel.append(note);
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
  function refreshPhoneRows(ctx, refreshMarker, refreshHead) {
    const { state, els } = ctx;
    const phone = state.phoneLayout;
    const collapsed = phone ? window.DASH_TERM_RAIL.collapsedList(state) : null;
    const key = phone && JSON.stringify([state.unlocked, state.activeId, state.foremen, collapsed,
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
    if (refreshHead) {
      for (const sec of els.srailList.querySelectorAll('.srail-sec')) {
        if (sec.dataset.repo) refreshHead(sec.dataset.repo);
      }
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
  const push = () => window.CT_PUSH;
  const seen = new Set();
  let previous;
  let lastMessage;
  let notify;
  let sendAlert;
  let pushSub = null;

  async function hydratePushSub() {
    if (!push().hasPushManager()) return null;
    try { pushSub = await window.pushManager.getSubscription(); } catch { pushSub = null; }
    return pushSub;
  }

  function initAlerts(activateSession, showNotice) {
    const embedded = window.DASH_TERM_CHROME.isEmbedded();
    const button = document.getElementById('btn-alerts');
    const key = window.DASH_TERM_PULSE.THEME_STORE_KEY;
    button.hidden = false;

    function applyNotifyButton(prefs) {
      notify = prefs;
      const on = notify.enabled && notify.events.terminal;
      button.classList.toggle('on', on);
      button.setAttribute('aria-pressed', String(on));
      return on;
    }

    function readNext(toggle = false) {
      try {
        const layout = JSON.parse(window.localStorage.getItem(key) ?? '{}');
        if (!layout || typeof layout !== 'object' || Array.isArray(layout)) throw new Error('Invalid Board layout.');
        const nextNotify = toggle ? rules.toggleTerminal(layout.notify) : layout.notify;
        return { ok: true, next: rules.normalizePrefs(nextNotify) };
      } catch (err) {
        showNotice('Could not ' + (toggle ? 'save' : 'read') + ' alert settings. ' + err.message);
        return { ok: false, next: null };
      }
    }

    function commitNotify(next) {
      try {
        const layout = JSON.parse(window.localStorage.getItem(key) ?? '{}');
        if (!layout || typeof layout !== 'object' || Array.isArray(layout)) throw new Error('Invalid Board layout.');
        layout.notify = next;
        window.localStorage.setItem(key, JSON.stringify(layout));
        return applyNotifyButton(next);
      } catch (err) {
        showNotice('Could not save alert settings. ' + err.message);
        return false;
      }
    }

    function refresh(toggle = false) {
      const parsed = readNext(toggle);
      if (!parsed.ok) return false;
      return toggle ? commitNotify(parsed.next) : applyNotifyButton(parsed.next);
    }

    async function subscribeFromClick(prefs) {
      const vapidKey = push().keyBytes() || await push().loadPushKey();
      if (!vapidKey) return showNotice('Could not read push key from the Board. ' + (push().keyError() || 'unavailable'));
      let sub;
      try {
        sub = await window.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: vapidKey });
      } catch (err) {
        return showNotice('Could not subscribe to push notifications. ' + (err?.message || 'subscribe failed'));
      }
      const json = typeof sub?.toJSON === 'function' ? sub.toJSON() : null;
      if (!json?.endpoint || !json?.keys) {
        return showNotice('Could not subscribe to push notifications. Invalid subscription returned.');
      }
      try {
        const reply = await push().post('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
        if (!reply.ok) return showNotice('Could not save push subscription on the Board. ' + push().replyReason(reply));
      } catch (err) {
        return showNotice('Could not save push subscription on the Board. ' + (err?.message || 'request failed'));
      }
      pushSub = sub;
      push().resetViewing();
    }

    async function syncOrUnsubscribe(prefs) {
      const sub = pushSub || await hydratePushSub();
      if (!sub) return;
      const anyOn = prefs.enabled && (prefs.events.needs || prefs.events.suite || prefs.events.idle || prefs.events.terminal);
      if (anyOn) {
        try {
          const reply = await push().post('/api/push/prefs', { endpoint: sub.endpoint, prefs });
          if (!reply.ok) showNotice('Could not update push settings. ' + push().replyReason(reply));
        } catch (err) {
          showNotice('Could not update push settings. ' + (err?.message || 'request failed'));
        }
        return;
      }
      const errors = [];
      if (typeof sub.unsubscribe === 'function') {
        try {
          const ok = await sub.unsubscribe();
          if (ok === false) errors.push('Could not unsubscribe in this browser.');
        } catch (err) {
          errors.push('Could not unsubscribe in this browser. ' + (err?.message || 'unsubscribe failed'));
        }
      }
      if (sub.endpoint) {
        try {
          const reply = await push().post('/api/push/unsubscribe', { endpoint: sub.endpoint });
          if (!reply.ok) errors.push('Could not remove push subscription on the Board. ' + push().replyReason(reply));
        } catch (err) {
          errors.push('Could not remove push subscription on the Board. ' + (err?.message || 'request failed'));
        }
      }
      pushSub = null;
      push().resetViewing();
      if (errors.length) showNotice(errors.join(' '));
    }

    refresh();
    if (push().hasPushManager()) {
      push().loadPushKey();
      hydratePushSub();
      if (!embedded) {
        document.addEventListener('visibilitychange', () => {
          if (document.hidden && push().hasViewing()) push().reportViewing(pushSub, null, true);
        });
        window.addEventListener('pagehide', () => {
          if (push().hasViewing()) push().reportViewing(pushSub, null, true);
        });
      }
    }
    window.addEventListener('storage', ev => {
      if (ev.key === key || ev.key === null) {
        refresh();
        if (push().hasPushManager()) hydratePushSub();
      }
    });
    button.addEventListener('click', async () => {
      const usePush = push().hasPushManager();
      let next;
      let on;
      if (usePush) {
        const parsed = readNext(true);
        if (!parsed.ok) return;
        next = parsed.next;
        on = next.enabled && next.events.terminal;
      } else {
        on = refresh(true);
        next = notify;
      }
      if (!on) {
        if (usePush) {
          await syncOrUnsubscribe(next);
          commitNotify(next);
        }
        return;
      }
      if (typeof window.Notification !== 'function') {
        if (usePush) commitNotify(next);
        return showNotice(embedded
          ? 'This browser shows alerts only while the Board is open.'
          : 'This browser does not support notifications.');
      }
      if (window.Notification.permission === 'denied') {
        if (usePush) commitNotify(next);
        return showNotice(embedded
          ? 'Notifications are blocked in this browser. Alerts show inside the Board.'
          : 'Allow notifications in your browser to receive terminal alerts.');
      }
      if (window.Notification.permission !== 'granted') {
        try {
          const perm = await window.Notification.requestPermission();
          if (perm !== 'granted') {
            if (usePush) commitNotify(next);
            return showNotice(embedded && perm === 'denied'
              ? 'Notifications are blocked in this browser. Alerts show inside the Board.'
              : 'Allow notifications in your browser to receive terminal alerts.');
          }
        } catch (err) {
          if (usePush) commitNotify(next);
          return showNotice('Could not request notification permission. ' + err.message);
        }
      }
      if (usePush) {
        if (pushSub?.endpoint) {
          try {
            const reply = await push().post('/api/push/prefs', { endpoint: pushSub.endpoint, prefs: next });
            if (reply.status === 404) await subscribeFromClick(next);
            else if (!reply.ok) showNotice('Could not update push settings. ' + push().replyReason(reply));
          } catch (err) {
            showNotice('Could not update push settings. ' + (err?.message || 'request failed'));
          }
        } else {
          await subscribeFromClick(next);
        }
        commitNotify(next);
      }
    });
    sendAlert = embedded ? null : event => showAlert(event, activateSession, showNotice);
  }

  // With a push subscription the server sends the alert, but not one for a turn that only this browser knows (onlyHere).
  function showAlert(event, activateSession, showNotice) {
    if (window.Notification?.permission !== 'granted' || (pushSub && !event.onlyHere)) return;
    try {
      const detail = event.agentDetail ? ` (${rules.cleanText(event.agentDetail, 40)})` : '';
      const body = rules.cleanText(event.done ? `${event.body} finished its turn` : `${event.body} needs input${detail}`);
      const alert = new window.Notification(event.title, { body, tag: event.key });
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
    const acked = ackVisibleDone(state);
    const sessions = state.unlocked ? state.sessions : [];
    const { rows, ...activity } = window.CT_TERM_STATUS.sessionActivity(sessions, state.tabs, state.hostAheadMs);
    if (window.DASH_TERM_CHROME.isEmbedded()) {
      const message = { type: 'conveyor-term-agent-state', ...activity, activeSessionId: state.activeId };
      const signature = JSON.stringify(message);
      if (signature !== lastMessage) {
        window.parent.postMessage(message, window.location.origin);
        lastMessage = signature;
      }
      return acked;
    }
    const { waitingCount: count, waitingSessions } = activity;
    const title = count ? `(${count} waiting) ${baseTitle}` : baseTitle;
    if (document.title !== title) document.title = title;
    const active = !document.hidden && document.hasFocus() ? state.activeId : null;
    push().reportViewing(pushSub, active);
    rules.rearmTerminalSeen(rows, seen, previous);
    const events = rules.terminalDiff(previous, rows, notify, seen, active);
    previous = state.unlocked ? rows : null;
    for (const event of events) {
      seen.add(event.key);
      const waitRow = waitingSessions.find(w => w.id === event.sessionId);
      sendAlert({ ...event, agentDetail: waitRow?.agentDetail || '' });
    }
    return acked;
  }

  function activityPoll(state, fetchJson, loadTerms, updateActivity, pollError, onAcked, onBrowserUrl) {
    let polling = false;

    return async function poll() {
      if (polling || state.unloading || !state.unlocked) return;
      const seq = state.loadTermsSeq;
      const current = () => seq === state.loadTermsSeq && state.unlocked && !state.unloading;
      polling = true;
      try {
        state.pollSeq += 1;
        const data = await fetchJson(window.CT_TERM_STATUS.activityUrl(state.tabs));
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
        const prevBrowser = onBrowserUrl ? new Map(state.sessions.map(s => [s.id, s.browserUrl || ''])) : null;
        state.doneSec = data.doneSec;
        updateActivity(rows);
        if (onBrowserUrl && prevBrowser) {
          for (const s of state.sessions) {
            if (s.browserUrl && s.browserUrl !== prevBrowser.get(s.id)) onBrowserUrl(s);
          }
        }
        const acked = syncActivity(state);
        if (onAcked) {
          for (const id of acked) onAcked(id);
        }
      } catch (err) {
        if (!current()) return;
        pollError('Could not refresh terminal activity. ' + err.message);
      } finally {
        polling = false;
      }
    };
  }

  function watchTerms(state, fetchJson, readTerms, updateActivity, syncNotice, onAcked, onBrowserUrl) {
    state.loadTermsSeq = 0;
    state.pollSeq = 0; // the number of the last activity poll that was sent; one poll is on its way at a time
    state.lockSeq = 0; // goes up at each lock, so that an answer from before one is known also after a new unlock
    let loading = false;
    let lastReturn = -Infinity;
    let timer;
    const poll = activityPoll(state, fetchJson, loadTerms, updateActivity, pollError, onAcked, onBrowserUrl);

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
      state.lockSeq += 1;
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
        // A hidden page polls only while a program's report waits for the server's answer: its alert is due now.
        const held = () => [...state.tabs.values()].some(entry => entry.heldTurns?.length);
        timer = window.setInterval(() => (!document.hidden || held()) && !loading && poll(), 5000);
      }
    }

    function refreshOnReturn() {
      const now = window.performance.now();
      if (loading || now - lastReturn < 1000) return;
      lastReturn = now;
      loadTerms();
    }

    function ackAndRefresh() {
      const acked = syncActivity(state);
      if (onAcked) {
        for (const id of acked) onAcked(id);
      }
    }

    window.addEventListener('focus', () => {
      ackAndRefresh();
      refreshOnReturn();
    });
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) {
        ackAndRefresh();
        refreshOnReturn();
      }
    });
    return { loadTerms, invalidate, lock, syncPolling };
  }

  function createRenameController({ els, state, actions }) {
    const pop = els.renamePopover;
    const form = els.formRename;
    const input = els.renameInput;
    const errEl = els.renameError;
    const cancelBtn = els.renameCancel;
    const saveBtn = els.renameSave;
    let targetId = null;
    let openerEl = null;
    let saveSeq = 0;

    function setErr(msg) {
      if (!errEl) return;
      errEl.textContent = msg || '';
      errEl.hidden = !msg;
    }

    function close(restoreFocus) {
      if (!pop || pop.hidden) return false;
      saveSeq += 1;
      pop.hidden = true;
      targetId = null;
      if (saveBtn) saveBtn.disabled = false;
      setErr('');
      const opener = openerEl;
      openerEl = null;
      if (restoreFocus && !state.openModal) {
        if (opener && document.documentElement.contains(opener) && actions.isVisible(opener)) {
          actions.focusQuiet(opener);
        } else {
          const entry = state.activeId ? state.tabs.get(state.activeId) : null;
          if (entry && entry.adapter) actions.focusEntry(entry);
        }
      }
      return true;
    }

    function open(sessionId, opener) {
      if (!pop || !input || !state.unlocked) return false;
      const session = state.sessions.find(s => s.id === sessionId);
      if (!session) return false;
      saveSeq += 1;
      targetId = sessionId;
      openerEl = opener || document.activeElement;
      input.value = session.label || session.id;
      setErr('');
      if (saveBtn) saveBtn.disabled = false;
      pop.hidden = false;
      actions.focusQuiet(input);
      if (typeof input.select === 'function') input.select();
      return true;
    }

    async function handleSubmit(ev) {
      ev.preventDefault();
      if (!targetId || !state.unlocked || state.unloading) return;
      const label = window.CT_TERM_STATUS.sanitizeProgramLabel(input.value, 64);
      if (!label) {
        setErr('Enter a session label (1–64 characters).');
        actions.focusQuiet(input);
        return;
      }
      const sid = targetId;
      const seq = ++saveSeq;
      if (saveBtn) saveBtn.disabled = true;
      setErr('');
      try {
        const res = await actions.postJson('/api/terms/rename', { sessionId: sid, label });
        if (seq !== saveSeq || !state.unlocked || state.unloading) return;
        const session = state.sessions.find(s => s.id === sid);
        if (!session) { close(true); return; }
        session.label = typeof res?.label === 'string' && res.label ? res.label : label;
        close(true);
        actions.renderChrome();
        actions.showNotice(`Renamed session to ${session.label}.`);
      } catch (err) {
        if (seq !== saveSeq || !state.unlocked || state.unloading) return;
        if (saveBtn) saveBtn.disabled = false;
        setErr(err?.message || 'Could not rename session.');
      }
    }

    if (form) form.addEventListener('submit', handleSubmit);
    if (cancelBtn) cancelBtn.addEventListener('click', () => close(true));
    document.addEventListener('pointerdown', ev => {
      if (pop && !pop.hidden && !pop.contains(ev.target) && !ev.target.closest?.('#pane-menu-rename, #btn-more-rename')) {
        close(false);
      }
    });
    return { open, close, handleEscape: () => close(true) };
  }

  const PROGRESS_STATE_CLASS = Object.freeze({
    1: 'is-normal',
    2: 'is-error',
    3: 'is-indeterminate',
    4: 'is-paused',
  });

  function activeProgress(progress) {
    return (progress && progress.state !== 0) ? progress : null;
  }

  function findProgressBar(el) {
    for (const child of el.children) {
      if (child.classList.contains('term-progress')) return child;
    }
    return null;
  }

  function syncElementProgress(el, entry) {
    if (!el) return;
    const p = activeProgress(entry && entry.progress);
    const existing = findProgressBar(el);
    if (!p) {
      if (existing) existing.remove();
      return;
    }
    let bar = existing;
    let fill;
    if (!bar) {
      bar = document.createElement('span');
      bar.setAttribute('aria-hidden', 'true');
      fill = document.createElement('span');
      fill.className = 'term-progress-fill';
      bar.appendChild(fill);
      el.appendChild(bar);
    } else {
      fill = bar.firstElementChild;
    }
    const pct = p.state === 3 ? 100 : p.value;
    bar.className = 'term-progress ' + PROGRESS_STATE_CLASS[p.state];
    bar.dataset.progressState = String(p.state);
    fill.dataset.progressValue = String(pct);
    fill.style.transform = `scaleX(${pct / 100})`;
  }

  function forSessionNodes(els, id, visit) {
    for (const tab of els.tabList.querySelectorAll('.gtab')) {
      if (tab.dataset.sessionId === id) visit(tab);
    }
    for (const item of els.srailList.querySelectorAll('.sitem')) {
      if (item.dataset.sessionId === id) visit(item);
    }
  }

  window.DASH_TERM_STATUS = Object.freeze({
    styles, displayAgent, backgroundStyle, syncTabTitle,
    marker, subtitle, fillTabExtras, fillRailExtras, syncElementExtras,
    panePill, liveTitleOf, ackVisibleDone, isDoneUnread, isSessionVisiblyViewed,
    activeProgress, syncElementProgress, forSessionNodes,
    renderSwitcher, refreshPhoneRows, railGrip, phoneRow,
    initAlerts, syncActivity, doneTimes, watchTerms, createRenameController,
  });
})();

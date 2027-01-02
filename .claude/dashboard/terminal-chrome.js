// SPDX-License-Identifier: Apache-2.0
// Chrome rendering for /terminal: status dots and labels, tab strip, session rail
// (including external Foremen), empty state, and status bar.
(() => {
  'use strict';

  function dotClassForStatus(status) {
    if (status === 'connected') return 'dot dot-ok';
    if (status === 'connecting') return 'dot dot-warn';
    if (status === 'error') return 'dot dot-bad';
    return 'dot dot-muted';
  }

  function sessionMarker(session, entry, container) {
    const status = effectiveStatus(session, entry);
    const marker = window.DASH_TERM_STATUS.marker(session, entry, status, dotClassForStatus(status), container);
    marker.word = marker.state?.textContent || statusLabel(status, session, entry);
    return marker;
  }

  function sameProgramStatus(a, b) {
    if (a === b) return true;
    if (!a || !b) return false;
    return a.state === b.state && a.kind === b.kind && a.progress === b.progress
      && a.label === b.label && a.doneAt === b.doneAt && a.note === b.note
      && a.paneCount === b.paneCount && a.paneIndex === b.paneIndex;
  }

  function setProgramStatus(ctx, entry, status) {
    if (!entry || entry.disposed || ctx.state.tabs.get(entry.id) !== entry) return;
    const session = ctx.state.sessions.find((s) => s.id === entry.id);
    const next = effectiveStatus(session, entry) === 'connected' ? status : null;
    if (sameProgramStatus(entry.programStatus, next) && !window.CT_TERM_STATUS.isNewDone(entry, session, next)) return;
    window.CT_TERM_STATUS.stampProgramDone(entry, session, next, Date.now(), ctx.state.pollSeq);
    if (next?.state !== 'blocked') entry.programWaitAt = '';
    else if (entry.programStatus?.state !== 'blocked') entry.programWaitAt = window.DASH_TERM_STATE.waitStamp(ctx.state);
    entry.programStatus = next;
    entry.programStatusSeq = (entry.programStatusSeq || 0) + 1;
    window.DASH_TERM_STATUS.syncActivity(ctx.state);
    refreshMarkers(ctx, session, entry);
  }

  function setEntryTitle(ctx, entry, rawTitle) {
    if (!entry || entry.disposed || ctx.state.tabs.get(entry.id) !== entry) return;
    const clean = window.CT_TERM_STATUS.sanitizeProgramLabel(rawTitle, 80);
    if (entry.liveTitle === clean) return;
    entry.liveTitle = clean;
    const session = ctx.state.sessions.find((s) => s.id === entry.id);
    refreshMarkers(ctx, session, entry);
  }

  function bindProgramStatus(ctx, entry, adapter) {
    if (!adapter || typeof adapter.onProgramStatusChange !== 'function') return null;
    return adapter.onProgramStatusChange((status) => setProgramStatus(ctx, entry, status));
  }

  function exitStatusOf(session, entry) {
    if (session && Number.isInteger(session.exitStatus)) return session.exitStatus;
    if (entry && Number.isInteger(entry.exitStatus)) return entry.exitStatus;
    return null;
  }

  function statusLabel(status, session, entry) {
    if (status === 'connected') return 'Connected';
    if (status === 'connecting') return entry?.reconnectAttempts ? 'Reconnecting…' : 'Connecting…';
    if (status === 'disconnected') return 'Disconnected';
    if (status === 'exited') {
      const code = exitStatusOf(session, entry);
      return code !== null ? `Exited (${code})` : 'Exited';
    }
    if (status === 'ended') return 'Ended';
    if (status === 'error') return 'Error';
    return 'Ready';
  }

  function effectiveStatus(session, entry) {
    if (entry && entry.status === 'ended') return 'ended';
    if (session && session.dead) return 'exited';
    return entry ? entry.status : 'idle';
  }

  function exitedChipClass(session, entry) {
    const code = exitStatusOf(session, entry);
    return code !== null && code !== 0 ? 'chip-bad' : 'chip-muted';
  }

  function statusChipClass(effStatus, session, entry) {
    if (effStatus === 'connected') return 'chip-ok';
    if (effStatus === 'error') return 'chip-bad';
    if (effStatus === 'exited') return exitedChipClass(session, entry);
    if (effStatus === 'ended') return 'chip-muted';
    return 'chip-warn';
  }

  function sessionHostLabel(session) {
    if (!session || session.kind !== 'shell-host') return '';
    return typeof session.host === 'string' ? session.host.trim() : '';
  }

  function sessionScopeLabel(session) {
    const host = sessionHostLabel(session);
    if (host) return host;
    return session && session.kind === 'shell-host' ? 'REMOTE' : 'LOCAL';
  }

  function railSectionTag(list) {
    const tags = new Set();
    for (const session of (Array.isArray(list) ? list : [])) {
      tags.add(sessionHostLabel(session) || (session && session.kind === 'shell-host' ? 'remote' : 'local'));
    }
    return tags.size ? [...tags].join(', ') : 'local';
  }

  function statusBarSessionLabel(session, entry) {
    if (!session) return entry.id;
    return session.repo ? `${sessionScopeLabel(session)} · ${session.repo}` : (session.label || session.id);
  }

  function buildCloseButton(className, sessionId, sessionLabel, actions) {
    const close = document.createElement('button');
    close.type = 'button';
    close.className = className;
    close.textContent = '×';
    close.setAttribute('aria-label', `Close ${sessionLabel}`);
    close.title = `Close ${sessionLabel}`;
    close.addEventListener('click', (ev) => {
      ev.stopPropagation();
      actions.openEndModal(sessionId);
    });
    return close;
  }

  function refreshMarker(el, session, entry) {
    const marker = sessionMarker(session, entry, el);
    el.querySelector('.dot').replaceWith(marker.dot);
    const sub = el.querySelector('.sitem-sub');
    if (sub?.matches('small')) sub.textContent = marker.word;
    else if (sub) window.DASH_TERM_STATUS.subtitle(sub, session, marker.state, marker.liveTitle);
    window.DASH_TERM_STATUS.syncElementExtras(el, session, marker);
    window.DASH_TERM_STATUS.syncElementProgress(el, entry);
    window.DASH_TERM_STATUS.syncTabTitle(el, session);
  }

  function refreshMarkers(ctx, session, entry, batch = false) {
    if (!session) return;
    window.DASH_TERM_STATUS.forSessionNodes(ctx.els, session.id, el => refreshMarker(el, session, entry));
    window.DASH_TERM_RAIL.refreshHead(ctx, session.repo || 'other', effectiveStatus);
    if (entry) updatePaneHead(ctx, entry, session);
    if (!batch) {
      refreshTabStatus(ctx);
      window.DASH_TERM_DISPLAY.syncClearControls(ctx);
    }
    if (entry && typeof ctx.actions.onAgentStateChange === 'function') ctx.actions.onAgentStateChange(entry);
  }

  function refreshTabStatus(ctx) {
    if (ctx.state.phoneLayout) window.DASH_TERM_STATUS.renderSwitcher(ctx, sessionMarker);
    else ctx.projectTabs.refresh();
  }

  function refreshSession(ctx, id) {
    const session = ctx.state.sessions.find((s) => s.id === id);
    if (session) refreshMarkers(ctx, session, ctx.state.tabs.get(id));
  }

  function updateActivity(ctx, rows) {
    const { state } = ctx;
    const resolve = window.DASH_TERM_STATUS.displayAgent;
    const changed = [];
    const stampChanged = [];
    for (const session of state.sessions) {
      const entry = state.tabs.get(session.id);
      const status = effectiveStatus(session, entry);
      const before = resolve(session, entry, status);
      const beforeMeta = `${session.mode}|${session.model}|${session.effort}`;
      const beforeUpdatedAt = session.agentUpdatedAt;
      const beforeDone = window.DASH_TERM_STATUS.doneTimes(session).join();
      const row = rows.get(session.id);
      const backgroundChanged = ['agentBackground', 'agentBackgroundError'].some(key => session[key] !== row[key]);
      // A build host that gave no answer keeps its row from before (keepRemoteSessions): that one was not asked for now.
      window.CT_TERM_STATUS.settleProgramDone(entry, row, state.doneSec, Date.now(), row === session ? 0 : state.pollSeq);
      window.CT_TERM_STATUS.settleHeldTurns(entry, row, state.hostAheadMs, Date.now());
      for (const key of ['agentState', 'agentDetail', 'agentUpdatedAt', 'agentDoneAt', 'agentDonePane', 'agentDoneSince', 'agentJustDone', 'agentMoreDone', 'agentNote', 'agentBackground', 'agentBackgroundError', 'agentPaneIndex', 'paneCount', 'agentSource', 'waitingSince', 'waitingBy', 'mode', 'model', 'effort', 'browserUrl']) {
        session[key] = row[key];
      }
      if (backgroundChanged ||
          !sameProgramStatus(before, resolve(session, entry, status)) || beforeDone !== window.DASH_TERM_STATUS.doneTimes(session).join()) changed.push([session, entry]);
      else if (entry && (beforeUpdatedAt !== session.agentUpdatedAt || beforeMeta !== `${session.mode}|${session.model}|${session.effort}`)) {
        stampChanged.push(entry);
      }
    }
    if (changed.length) {
      window.DASH_TERM_STATUS.syncActivity(state);
      for (const [session, entry] of changed) refreshMarkers(ctx, session, entry, true);
      refreshTabStatus(ctx);
    }
    if (typeof ctx.actions.onAgentStateChange === 'function') {
      for (const entry of stampChanged) ctx.actions.onAgentStateChange(entry);
    }
    window.DASH_TERM_DISPLAY.syncClearControls(ctx);
    renderStatusBar(ctx); // the time since the last turn
  }

  function setEntryProgress(ctx, entry, progress) {
    if (!entry || entry.disposed || ctx.state.tabs.get(entry.id) !== entry) return false;
    const next = window.DASH_TERM_STATUS.activeProgress(progress);
    const prev = entry.progress;
    if (!prev && !next) return false;
    if (prev && next && prev.state === next.state && prev.value === next.value) return false;
    entry.progress = next;
    window.DASH_TERM_STATUS.forSessionNodes(ctx.els, entry.id, el => window.DASH_TERM_STATUS.syncElementProgress(el, entry));
    return true;
  }

  function sessionTab(ctx, session, short, cli) {
    const { state, actions } = ctx;
    const entry = state.tabs.get(session.id);
    const name = session.label || session.id;
    const isActive = session.id === state.activeId;
    const tab = document.createElement('div');
    tab.className = 'gtab' + (isActive ? ' active' : '');
    tab.dataset.sessionId = session.id;
    tab.setAttribute('role', 'presentation');
    const sel = document.createElement('button');
    sel.type = 'button';
    sel.className = 'gtab-sel';
    sel.setAttribute('role', 'tab');
    sel.setAttribute('aria-selected', String(isActive));
    const markerObj = sessionMarker(session, entry, tab);
    if (entry) updatePaneHead(ctx, entry, session);
    const label = document.createElement('span');
    label.className = 'gtab-label';
    label.textContent = short;
    const cliLabel = document.createElement('span');
    cliLabel.className = 'tab-cli';
    cliLabel.textContent = cli;
    sel.append(markerObj.dot, label, cliLabel);
    window.DASH_TERM_STATUS.fillTabExtras(sel, session, markerObj);
    tab.append(sel, buildCloseButton('gtab-close', session.id, name, actions));
    window.DASH_TERM_STATUS.syncTabTitle(tab, session);
    window.DASH_TERM_STATUS.syncElementProgress(tab, entry);
    tab.addEventListener('click', () => { actions.activateSession(session.id); });
    return tab;
  }

  function renderTabs(ctx) {
    window.DASH_TERM_STATUS.syncActivity(ctx.state);
    ctx.projectTabs.render();
    if (ctx.state.phoneLayout) window.DASH_TERM_STATUS.renderSwitcher(ctx, sessionMarker);
  }

  function renderRail(ctx) {
    const { els, state } = ctx;
    if (state.railDrag) return;
    if (window.DASH_TERM_STATUS.refreshPhoneRows(ctx, refreshMarker, repo => window.DASH_TERM_RAIL.refreshHead(ctx, repo, effectiveStatus))) return;
    const focused = document.activeElement?.dataset.railKey;
    els.srail.querySelector('strong').textContent = `Terminals (${state.sessions.length})`;
    els.srailList.textContent = '';
    const groups = window.DASH_TERM_STATE.groupSessionsByRepo(state);
    const externalForemen = state.unlocked ? state.foremen.filter((f) => f && f.external && !f.managed) : [];
    if (groups.size === 0 && externalForemen.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'srail-empty';
      empty.textContent = state.unlocked ? 'No open sessions.' : 'Unlock to view sessions.';
      els.srailList.appendChild(empty);
      return;
    }
    for (const [repo, list] of groups.entries()) {
      els.srailList.appendChild(buildRailSection(ctx, repo, list, groups.size));
    }
    for (const fm of externalForemen) {
      const box = document.createElement('div');
      box.className = 'srail-ext';
      box.dataset.repo = fm.repo || '';
      const name = document.createElement('span');
      name.className = 'srail-ext-name';
      name.textContent = fm.group && Array.isArray(fm.projects) ? fm.projects.join(', ') : (fm.repo || 'Foreman');
      const note = document.createElement('span');
      note.className = 'srail-ext-note';
      note.textContent = 'Running in another terminal';
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'btn srail-ext-btn';
      btn.dataset.repo = fm.repo || '';
      btn.textContent = 'Take over';
      btn.addEventListener('click', () => { ctx.actions.openTakeoverModal(fm); });
      box.append(name, note, btn);
      els.srailList.appendChild(box);
    }
    if (focused) {
      const grip = [...els.srailList.querySelectorAll('.rail-grip, .srail-toggle')].find(el => el.dataset.railKey === focused);
      if (grip) ctx.actions.focusQuiet(grip);
      else if (state.railOpener) ctx.actions.focusQuiet(els.railClose);
    }
  }

  function buildRailSection(ctx, repo, list, count) {
    const sec = document.createElement('div');
    sec.className = 'srail-sec';
    sec.dataset.repo = repo;
    const head = document.createElement('div');
    head.className = 'srail-head';
    window.DASH_TERM_RAIL.fillHead(head, ctx, repo, list, count, effectiveStatus, () => renderRail(ctx));
    sec.appendChild(head);
    if (!window.DASH_TERM_RAIL.isCollapsed(ctx.state, repo)) {
      for (const session of list) {
        const row = buildRailItem(ctx, session);
        if (list.length > 1) row.prepend(window.DASH_TERM_STATUS.railGrip(ctx, repo, session));
        sec.appendChild(row);
      }
    }
    return sec;
  }

  function buildRailItem(ctx, session) {
    const { state, actions } = ctx;
    const entry = state.tabs.get(session.id);
    const name = session.label || session.id;
    const item = document.createElement('div');
    item.className = 'sitem' + (session.id === state.activeId ? ' active' : '') + (session.dead ? ' sitem-dead' : '');
    item.dataset.sessionId = session.id;
    const sel = document.createElement('button');
    sel.type = 'button';
    sel.className = 'sitem-sel';
    const close = buildCloseButton('sitem-close', session.id, name, actions);
    const marker = sessionMarker(session, entry, item);
    if (state.phoneLayout) {
      window.DASH_TERM_STATUS.phoneRow(sel, close, session, marker, session.id === state.activeId);
    } else {
      fillRailLabel(sel, session, entry, marker);
    }
    item.append(sel, close);
    window.DASH_TERM_STATUS.syncElementProgress(item, entry);
    item.addEventListener('click', () => { actions.activateSession(session.id); });
    return item;
  }

  function fillRailLabel(sel, session, entry, markerObj) {
    const top = document.createElement('span');
    top.className = 'sitem-top';
    const lbl = document.createElement('span');
    lbl.textContent = window.DASH_TERM_UI.sessionNameWithSubtitle(session);
    top.append(markerObj.dot, lbl);
    if (session.dead) {
      const badge = document.createElement('span');
      badge.className = 'chip ' + exitedChipClass(session, entry);
      badge.textContent = 'exited';
      top.appendChild(badge);
    }
    const sub = document.createElement('span');
    sub.className = 'sitem-sub';
    sel.append(top, sub);
    window.DASH_TERM_STATUS.fillRailExtras(sel, top, sub, session, markerObj);
  }

  function renderEmptyState(ctx) {
    const { els, state, actions } = ctx;
    const hasActive = Boolean(state.activeId && state.tabs.has(state.activeId));
    els.paneHost.hidden = !hasActive;
    els.empty.hidden = hasActive;
    if (hasActive) return;
    els.emptyUnlock.hidden = true;
    els.emptyNew.hidden = true;
    els.emptyLogin.hidden = true;
    els.emptyPolicy.hidden = true;
    if (state.unauth) {
      actions.setText(els.emptyTitle, 'Log in required');
      actions.setText(els.emptyText, 'Log in to the Board to open terminals.');
      actions.syncEmptyLogin();
      els.emptyLogin.hidden = false;
    } else if (!state.enrolled || state.mode === 'off') {
      actions.setText(els.emptyTitle, 'Terminals disabled');
      if (state.meLoading) {
        actions.setText(els.emptyText, 'Checking account permissions…');
      } else if (state.me && state.me.role === 'admin') {
        actions.setText(els.emptyText, 'Turn terminals on here, or from the CLI with dashboard_server.py terminals local --owner <admin>.');
        els.emptyPolicy.hidden = false;
      } else if (state.meError) {
        actions.setText(els.emptyText, 'Could not check account permissions. Reload or use dashboard_server.py terminals local --owner <admin>.');
      } else {
        actions.setText(els.emptyText, 'Only an admin can change terminal mode.');
      }
    } else if (!state.unlocked) {
      actions.setText(els.emptyTitle, 'Terminals locked');
      actions.setText(els.emptyText, 'Unlock this browser to view and open terminal sessions.');
      els.emptyUnlock.hidden = false;
    } else {
      actions.setText(els.emptyTitle, 'No terminal open');
      actions.setText(els.emptyText, 'Start a local shell or pick an existing session from the rail.');
      els.emptyNew.hidden = false;
    }
  }

  function renderStatusBar(ctx) {
    const { els, state, actions } = ctx;
    const isMfa = state.mode === 'admin-mfa';
    const lockText = !state.enrolled || state.mode === 'off'
      ? 'Disabled'
      : (isMfa ? (state.unlocked ? 'Unlocked' : 'Locked') : (state.unlocked ? 'Board session' : 'Locked'));
    actions.setText(els.sbarLock, lockText);
    els.btnLock.hidden = !isMfa;
    const lockLabel = state.unlocked ? 'Lock' : 'Unlock';
    actions.setText(els.btnLock.querySelector('span'), lockLabel);
    els.btnLock.setAttribute('aria-label', lockLabel);
    els.btnLock.disabled = state.unauth || !isMfa;
    els.btnPolicy.disabled = state.unauth;
    const canNew = !state.unauth && state.enrolled && state.mode !== 'off';
    els.btnNew.disabled = !canNew;
    const plus = els.tabList.querySelector('.gtab-plus');
    if (plus) plus.disabled = !canNew;
    els.btnRailNew.disabled = !canNew;
    window.DASH_TERM_DISPLAY.syncPopoutHref(state);
    const session = state.sessions.find((s) => s.id === state.activeId);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if (window.DASH_TERM_CHAT_STATUS?.render({ els, state, session, entry, actions, effectiveStatus })) return;
    if ((!session && !(entry && (entry.status === 'ended' || entry.status === 'exited'))) || !entry) {
      els.sbarDot.className = 'dot dot-muted';
      actions.setText(els.sbarSession, 'No active session');
      els.sbarState.hidden = true;
      actions.setText(els.sbarDims, '—');
      return;
    }
    const effStatus = effectiveStatus(session, entry);
    const agent = session && window.DASH_TERM_STATUS.displayAgent(session, entry, effStatus);
    const background = window.DASH_TERM_STATUS.backgroundStyle(session?.agentBackground, agent?.state);
    els.sbarDot.className = background ? 'dot ' + background[0] : dotClassForStatus(effStatus);
    actions.setText(els.sbarSession, statusBarSessionLabel(session, entry));
    els.sbarState.hidden = false;
    els.sbarState.className = 'chip ' + statusChipClass(effStatus, session, entry);
    actions.setText(els.sbarState, background?.[1] || statusLabel(effStatus, session, entry));
    actions.setText(els.sbarDims, entry.cols && entry.rows ? (entry.passive ? `Wide · ${entry.cols}×${entry.rows} (passive)` : `${entry.cols}×${entry.rows}`) : '—');
  }

  // card: the blocked card a Foreman opened from Needs You looks at first.
  function parseOpenParam(search) {
    const spec = parseOpenTarget(search), card = (new URLSearchParams(search).get('card') || '').trim();
    return spec && spec.kind === 'foreman' && /^c\d{8}T\d{6}-[\w.-]{1,200}$/.test(card) ? { ...spec, card } : spec;
  }

  function parseOpenTarget(search) {
    const params = new URLSearchParams(search);
    const raw = (params.get('open') || '').trim();
    const repoParam = (params.get('repo') || '').trim();
    if (!raw) return null;
    const idx = raw.indexOf(':');
    if (idx === -1) {
      if (repoParam) return { kind: raw.toLowerCase(), repo: repoParam };
      return { kind: null, repo: raw };
    }
    const kind = raw.slice(0, idx).trim().toLowerCase();
    const repo = raw.slice(idx + 1).trim();
    return repo ? { kind: kind || null, repo } : null;
  }

  function parseSessionParam(search) {
    const raw = (new URLSearchParams(search || '').get('session') || '').trim();
    return raw || null;
  }

  const LAST_SESSION_KEY = 'conveyor-terminal-last-session-1';

  function readLastSession() {
    try {
      const raw = window.localStorage.getItem(LAST_SESSION_KEY);
      return typeof raw === 'string' && raw.trim() ? raw.trim() : null;
    } catch {
      return null;
    }
  }

  function writeLastSession(id) {
    if (typeof id !== 'string' || !id.trim()) return;
    try {
      window.localStorage.setItem(LAST_SESSION_KEY, id.trim());
    } catch { /* Private storage can be unavailable. */ }
  }

  function parseOpenMessage(data) {
    if (!data || typeof data !== 'object' || Array.isArray(data) || data.type !== 'conveyor-term-open') return null;
    const sp = new URLSearchParams();
    for (const k of ['open', 'repo', 'session', 'card']) {
      if (!Object.prototype.hasOwnProperty.call(data, k)) continue;
      const v = data[k];
      if (typeof v === 'string' && v.trim()) sp.set(k, v.trim());
    }
    const qs = sp.toString();
    if (!qs) return null;
    const open = parseOpenParam(qs);
    const session = parseSessionParam(qs);
    return (open || session) ? { open, session } : null;
  }

  function handleParentMessage(ctx, ev) {
    if (!ev || ev.origin !== window.location.origin) return;
    if (!window.parent || window.parent === window || ev.source !== window.parent) return;
    if (ev.data && typeof ev.data === 'object' && !Array.isArray(ev.data) && ev.data.type === 'conveyor-term-keyboard-closed') {
      ctx.actions.handleKeyboardDismissed();
      return;
    }
    const spec = parseOpenMessage(ev.data);
    if (!spec) return;
    const { els, state, actions } = ctx;
    if (spec.session) {
      state.pendingSession = spec.session;
      state.pendingOpen = spec.open;
    } else if (spec.open) {
      state.pendingSession = null;
      state.pendingOpen = spec.open;
    }
    if (!state.unlocked) {
      if (state.enrolled && state.mode !== 'off' && !state.openModal) actions.openUnlockModal();
      return;
    }
    if (spec.open && !spec.session && state.openModal === els.modalNew) {
      state.pendingOpen = null;
      actions.openNewModal(spec.open);
      return;
    }
    actions.applyPendingOpen(spec);
  }

  function populateCliOptions(els) {
    els.newCli.textContent = '';
    for (const item of window.DASH_TERM_UI.CLI_OPTIONS) {
      if (item.value === 'shell-local') continue;
      const opt = document.createElement('option');
      opt.value = item.value;
      opt.textContent = item.label;
      els.newCli.appendChild(opt);
    }
  }

  function focusEscapeKey(ev) {
    if (ev.altKey || ev.metaKey) return '';
    if (ev.key === 'F6' && !ev.ctrlKey) return 'f6';
    if (ev.key === 'Escape' && ev.ctrlKey && ev.shiftKey) return 'esc';
    return '';
  }

  function requestParentFocus() {
    if (!isEmbedded() || !window.parent || window.parent === window) return false;
    try {
      window.parent.postMessage({ type: 'conveyor-term-focus-escape' }, window.location.origin);
      return true;
    } catch {
      return false;
    }
  }

  function updatePaneHead(ctx, entry, session) {
    if (!entry) return;
    session ||= ctx.state.sessions.find((s) => s.id === entry.id);
    if (!session) return;
    entry.headLeft.textContent = '';
    const strong = document.createElement('strong');
    strong.textContent = window.DASH_TERM_UI.sessionNameWithSubtitle(session);
    entry.headLeft.appendChild(strong);
    if (session.repo) entry.headLeft.appendChild(document.createTextNode(` · ${sessionScopeLabel(session)} · ${session.repo}`));
    const dims = entry.cols && entry.rows ? `${entry.cols}×${entry.rows}` : '—';
    const info = document.createElement('span');
    const markerObj = sessionMarker(session, entry, info);
    window.DASH_TERM_STATUS.subtitle(info, session, markerObj.state, markerObj.liveTitle);
    info.prepend(markerObj.dot);
    const pill = window.DASH_TERM_STATUS.panePill(markerObj.agent);
    if (pill) entry.headLeft.append(pill);
    entry.headRight.replaceChildren(info, ` · ${dims}`);
  }

  function fillBannerDiscText(el, info) {
    el.textContent = '';
    const strong = document.createElement('strong');
    if (info.kind === 'exited') {
      strong.textContent = window.DASH_TERM_UI.exitedBannerText(info.exitStatus);
      el.append(strong, document.createTextNode(' Output is shown below.'));
      return;
    }
    if (info.kind === 'error') {
      strong.textContent = 'Error.';
      el.append(strong, document.createTextNode(` ${info.message}`));
      return;
    }
    const code = document.createElement('code');
    code.textContent = 'conveyor-term';
    if (info.kind === 'ended') {
      strong.textContent = 'Session ended.';
      el.append(strong, document.createTextNode(' This session is no longer in '), code, document.createTextNode('.'));
      return;
    }
    strong.textContent = 'Disconnected.';
    el.append(strong, document.createTextNode(' Connection closed. Reconnect to check the session in '), code, document.createTextNode('.'));
  }

  function isEmbedded() {
    try { return window.self !== window.top; } catch { return true; }
  }

  function applyEmbeddedChrome() {
    const embedded = isEmbedded();
    document.getElementById('term-shell').classList.toggle('embedded', embedded);
    if (!embedded) return;
    window.DASH_TERM_DISPLAY.syncPopoutHref(null);
    for (const el of document.querySelectorAll('.tbar .brand-mini, .tbar .nav-link')) {
      el.hidden = true;
    }
  }

  function mountOptions(entry) {
    return window.DASH_TERM_DISPLAY.resolveMountOptions(entry, document, window);
  }

  function syncAdapterTheme(entry, theme) {
    window.DASH_TERM_DISPLAY.syncThemeForEntry(entry, document, window, theme);
  }

  function syncAdaptersTheme(ctx) {
    window.DASH_TERM_DISPLAY.syncThemeForAll(ctx.state.tabs, document, window);
  }

  function syncAdaptersFontSize(ctx) {
    return window.DASH_TERM_DISPLAY.syncFontSizeForAll(ctx.state.tabs, window, ctx.els.shell);
  }

  function watchTheme(ctx) {
    const onTheme = () => syncAdaptersTheme(ctx);
    let obs = null;
    if (typeof window.MutationObserver === 'function' && document.documentElement) {
      obs = new window.MutationObserver(onTheme);
      obs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    }
    let mq = null;
    if (typeof window.matchMedia === 'function') {
      mq = window.matchMedia('(prefers-color-scheme: light)');
      if (mq && typeof mq.addEventListener === 'function') mq.addEventListener('change', onTheme);
    }
    const cleanup = () => {
      if (obs) obs.disconnect();
      if (mq && typeof mq.removeEventListener === 'function') mq.removeEventListener('change', onTheme);
    };
    window.addEventListener('pagehide', cleanup, { once: true });
    return cleanup;
  }

  function remeasureAdaptersFont(ctx) {
    for (const entry of ctx.state.tabs.values()) {
      if (entry.adapter && typeof entry.adapter.remeasureFont === 'function') entry.adapter.remeasureFont();
    }
  }

  const EXTERNAL_NOTICE = 'Running in another terminal. Use the interactive takeover prompt to take control.';

  function hasLastingError(state) {
    return Boolean(state.loadError || state.pollError || state.foremenError || state.hostError);
  }

  function restoreLastingError(ctx) {
    if (!ctx.state.noticeText || ctx.state.noticeText === EXTERNAL_NOTICE || !hasLastingError(ctx.state)) return false;
    showNotice(ctx, '');
    return true;
  }

  function syncNotice(ctx) {
    const { els, state, actions } = ctx;
    // The notice of a Foreman in another terminal ends when that Foreman moves here or stops.
    if (state.noticeForeman && !window.DASH_TERM_MODALS.foremanForRepo(state, state.noticeForeman)?.external) state.noticeText = state.noticeForeman = '';
    const msg = state.noticeText || state.loadError || state.pollError || state.foremenError || state.hostError || '';
    const wasHidden = els.notice.hidden;
    actions.setText(els.noticeText || els.notice, msg);
    if (els.btnNoticeDismiss) els.btnNoticeDismiss.hidden = !state.noticeText;
    els.notice.hidden = !msg;
    if (wasHidden !== els.notice.hidden) actions.fitVisibleEntries();
  }

  // foreman: the project whose Foreman runs in another terminal, when the notice says that.
  function showNotice(ctx, text, sessionId, sticky, foreman) {
    ctx.state.noticeText = text || '';
    ctx.state.noticeForeman = foreman || '';
    ctx.state.noticeSessionId = ctx.state.noticeText ? (sessionId || null) : null;
    ctx.state.noticeSticky = Boolean(ctx.state.noticeText && sticky);
    syncNotice(ctx);
  }

  function clearNotice(ctx) {
    if (ctx.state.noticeText && (!ctx.state.noticeSticky || hasLastingError(ctx.state))) showNotice(ctx, '');
  }

  function clearExternalNotice(ctx, sessionId) {
    if (ctx.state.noticeText === EXTERNAL_NOTICE && (!sessionId || ctx.state.noticeSessionId === sessionId)) {
      showNotice(ctx, '');
    } else if (!restoreLastingError(ctx)) {
      syncNotice(ctx);
    }
  }

  function setElInert(el, on) {
    if (!el) return;
    el.inert = on;
    if (on) el.setAttribute('inert', '');
    else el.removeAttribute('inert');
  }

  function syncPanesInert(ctx) {
    const { els, state, actions } = ctx;
    const pulseSheet = Boolean(actions.isPulseSheetOpen());
    const rail = state.railSheetOpen && state.phoneLayout;
    const on = Boolean(state.openModal) || pulseSheet || rail;
    const historyOpen = actions.isHistoryOpen();
    setElInert(els.panes, on);
    setElInert(els.paneHost, historyOpen);
    setElInert(els.touchModStrip, on);
    setElInert(els.touchBar, on);
    setElInert(els.touchMoreSheet, on);
    setElInert(els.tbar, pulseSheet || rail);
    setElInert(els.srail, pulseSheet);
    setElInert(els.sbar, pulseSheet || rail);
    setElInert(document.getElementById('sbar-alert'), pulseSheet || rail);
    actions.syncTouchBar();
  }

  function setBackgroundInert(ctx, on) {
    setElInert(ctx.els.shell, on);
    syncPanesInert(ctx);
  }

  function focusEntry(ctx, entry) {
    if (!entry || entry.viewMode === 'chat' || window.DASH_TERM_UI?.isBrowserTarget?.(document.activeElement) || !entry.adapter || typeof entry.adapter.focusQuiet !== 'function') return;
    if (!ctx.actions.shouldFocusTerminal()) return;
    entry.adapter.focusQuiet();
  }

  function isVisible(el) {
    return Boolean(el && !el.hidden && !el.disabled && el.closest && !el.closest('[hidden]'));
  }

  function restoreTermFocus(ctx, fallbackEl) {
    const entry = ctx.state.activeId ? ctx.state.tabs.get(ctx.state.activeId) : null;
    if (entry && entry.adapter && ctx.actions.shouldFocusTerminal()) {
      focusEntry(ctx, entry);
      return;
    }
    ctx.actions.focusQuiet(fallbackEl);
  }

  function restoreFocusAfterModal(ctx, opener) {
    if (opener && opener !== document.body && document.documentElement.contains(opener) && isVisible(opener)) {
      ctx.actions.focusQuiet(opener);
      return;
    }
    restoreTermFocus(ctx, isVisible(ctx.els.emptyNew) ? ctx.els.emptyNew : ctx.els.btnNew);
  }

  function clearModalSecrets(ctx, modalEl) {
    const { els, state, actions } = ctx;
    if (modalEl === els.modalUnlock) {
      els.unlockCode.value = '';
      actions.setErr(els.unlockError, '');
    } else if (modalEl === els.modalNew) {
      state.newKind = null;
      els.newSession.value = 'foreman';
      els.newMode.value = 'auto';
      els.newModel.value = '';
      delete els.newModel.dataset.repo;
      delete els.newModel.dataset.cli;
      delete els.newModel.dataset.kind;
      els.newEffort.value = '';
      delete els.newEffort.dataset.cli;
      delete els.newEffort.dataset.model;
      delete els.newCli.dataset.kind;
      delete els.newCli.dataset.repo;
      delete els.newCli.dataset.setup;
      actions.syncCliOptions();
      actions.setErr(els.newError, '');
    } else if (modalEl === els.modalPolicy) {
      els.policyCode.value = '';
      els.policyOrigin.value = '';
      actions.setErr(els.policyError, '');
      els.policySubmit.disabled = false;
    } else if (modalEl === els.modalTakeover) {
      state.takeoverRepo = null;
      actions.setErr(els.takeoverError, '');
      els.takeoverSubmit.disabled = false;
    } else {
      actions.clearUiModalState(modalEl);
    }
  }

  function setModalState(ctx, modalEl, open, focusTarget, openerEl) {
    const { state, actions } = ctx;
    if (open) {
      if (state.railOpener) {
        openerEl = state.railOpener;
        actions.setRailSheetOpen(false);
      }
      if (!state.openModal) state.modalOpener = openerEl !== undefined ? openerEl : document.activeElement;
      if (state.openModal && state.openModal !== modalEl) state.openModal.hidden = true;
      state.openModal = modalEl;
      modalEl.hidden = false;
      setBackgroundInert(ctx, true);
      actions.focusQuiet(focusTarget);
      return;
    }
    if (state.openModal !== modalEl) return;
    modalEl.hidden = true;
    state.openModal = null;
    setBackgroundInert(ctx, false);
    const opener = state.modalOpener;
    state.modalOpener = null;
    clearModalSecrets(ctx, modalEl);
    restoreFocusAfterModal(ctx, opener);
  }

  function watchFonts(ctx, onRefit) {
    if (!document.fonts || !document.fonts.ready || typeof document.fonts.ready.then !== 'function') return;
    document.fonts.ready.then(() => {
      if (ctx.state.unloading) return;
      remeasureAdaptersFont(ctx);
      onRefit();
    }).catch(() => { /* font load failure must not surface as unhandled rejection */ });
  }

  function collectNewModalEls(byId) {
    return {
      modalNew: byId('modal-new'),
      formNew: byId('form-new'),
      newClose: byId('new-close'),
      newCancel: byId('new-cancel'),
      newSubmit: byId('new-submit'),
      newProject: byId('new-project'),
      newSession: byId('new-session'),
      newCliRow: byId('new-cli-row'),
      newCli: byId('new-cli'),
      newWhereRow: byId('new-where-row'),
      newWhere: byId('new-where'),
      newWhereLocal: byId('new-where-local'),
      newWhereHost: byId('new-where-host'),
      newModelRow: byId('new-model-row'),
      newModel: byId('new-model'),
      newModelNote: byId('new-model-note'),
      newEffortRow: byId('new-effort-row'),
      newEffort: byId('new-effort'),
      newModeRow: byId('new-mode-row'),
      newMode: byId('new-mode'),
      newChoiceTitle: byId('new-choice-title'),
      newChoiceDesc: byId('new-choice-desc'),
      newCliNote: byId('new-cli-note'),
      newResearchDirty: byId('new-research-dirty'),
      newResearchDirtyTitle: byId('new-research-dirty-title'),
      newResearchDirtyDesc: byId('new-research-dirty-desc'),
      newError: byId('new-error'),
    };
  }

  function collectChromeEls(byId) {
    return {
      shell: byId('term-shell'),
      tbar: document.querySelector('.tbar'),
      btnRail: byId('btn-rail'),
      railClose: byId('rail-close'),
      btnRailNew: byId('btn-rail-new'),
      btnRailHide: byId('btn-rail-hide'),
      btnNew: byId('btn-new'),
      btnLock: byId('btn-lock-toggle'),
      tabList: byId('tab-list'),
      srail: byId('srail'),
      srailList: byId('srail-list'),
      panes: byId('panes'),
      notice: byId('term-notice'),
      noticeText: byId('term-notice-text'),
      btnNoticeDismiss: byId('btn-notice-dismiss'),
      empty: byId('term-empty'),
      emptyTitle: byId('empty-title'),
      emptyText: byId('empty-text'),
      emptyUnlock: byId('btn-empty-unlock'),
      emptyNew: byId('btn-empty-new'),
      emptyLogin: byId('btn-empty-login'),
      paneHost: byId('pane-host'),
      sbar: byId('sbar'),
      sbarDot: byId('sbar-dot'),
      sbarSession: byId('sbar-session'),
      sbarState: byId('sbar-state'),
      sbarDims: byId('sbar-dims'),
      sbarLock: byId('sbar-lock'),
      modalUnlock: byId('modal-unlock'),
      formUnlock: byId('form-unlock'),
      unlockClose: byId('unlock-close'),
      unlockCancel: byId('unlock-cancel'),
      unlockSubmit: byId('unlock-submit'),
      unlockModeRow: byId('unlock-mode-row'),
      unlockMode: byId('unlock-mode'),
      unlockCodeRow: byId('unlock-code-row'),
      unlockCode: byId('unlock-code'),
      unlockError: byId('unlock-error'),
      ...collectNewModalEls(byId),
    };
  }

  function handleRailKeydown(ctx, ev) {
    if (ev.key === 'Escape') {
      ev.preventDefault();
      ctx.actions.setRailSheetOpen(false);
      return;
    }
    if (ev.key !== 'Tab') return;
    const buttons = [...ctx.els.srail.querySelectorAll('button:enabled:not(#btn-rail-hide)')].filter(isVisible);
    const first = buttons[0];
    const last = buttons[buttons.length - 1];
    if (first && document.activeElement === (ev.shiftKey ? first : last)) {
      ev.preventDefault();
      ctx.actions.focusQuiet(ev.shiftKey ? last : first);
    }
  }

  function handleFocusEscape(ctx, ev) {
    const { els, state, actions } = ctx;
    const kind = focusEscapeKey(ev);
    if (!kind || state.openModal) return false;
    ev.preventDefault();
    ev.stopPropagation();
    const inPanes = els.panes.contains(document.activeElement);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    const preferred = state.splitIds ? els.btnSplit : (state.railCollapsed ? els.btnNew : els.btnRail);
    const target = isVisible(preferred) ? preferred : els.btnNew;
    if (!inPanes) {
      const leaveChrome = kind === 'esc' || ev.shiftKey || document.activeElement === target;
      if (leaveChrome && requestParentFocus()) return true;
      if (kind === 'f6' && entry && entry.adapter) { focusEntry(ctx, entry); return true; }
      if (requestParentFocus()) return true;
    }
    actions.focusQuiet(target);
    return true;
  }

  function createTermChrome(deps) {
    applyEmbeddedChrome();
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
    };
    ctx.projectTabs = window.DASH_TERM_DISPLAY.createProjectTabs(ctx, sessionTab, effectiveStatus);
    return {
      renderTabs: () => renderTabs(ctx),
      updateActivity: (rows) => updateActivity(ctx, rows),
      refreshSession: id => refreshSession(ctx, id),
      renderRail: () => renderRail(ctx),
      renderEmptyState: () => renderEmptyState(ctx),
      renderStatusBar: () => renderStatusBar(ctx),
      setEntryProgress: (entry, progress) => setEntryProgress(ctx, entry, progress),
      bindProgramStatus: (entry, adapter) => bindProgramStatus(ctx, entry, adapter),
      setProgramStatus: (entry, status) => setProgramStatus(ctx, entry, status),
      setEntryTitle: (entry, title) => setEntryTitle(ctx, entry, title),
      updatePaneHead: (entry) => updatePaneHead(ctx, entry),
      populateCliOptions: () => populateCliOptions(ctx.els),
      mountOptions,
      syncAdapterTheme,
      syncAdaptersFontSize: () => syncAdaptersFontSize(ctx),
      watchTheme: () => watchTheme(ctx),
      watchFonts: (onRefit) => watchFonts(ctx, onRefit),
      restoreLastingError: () => restoreLastingError(ctx),
      syncNotice: () => syncNotice(ctx),
      showNotice: (text, sessionId, sticky, foreman) => showNotice(ctx, text, sessionId, sticky, foreman),
      clearNotice: () => clearNotice(ctx),
      clearExternalNotice: (sessionId) => clearExternalNotice(ctx, sessionId),
      EXTERNAL_NOTICE,
      syncPanesInert: () => syncPanesInert(ctx),
      setModalState: (modalEl, open, focusTarget, opener) => setModalState(ctx, modalEl, open, focusTarget, opener),
      focusEntry: (entry) => focusEntry(ctx, entry),
      isVisible,
      restoreTermFocus: (fallbackEl) => restoreTermFocus(ctx, fallbackEl),
      handleParentMessage: (ev) => handleParentMessage(ctx, ev),
      handleRailKeydown: (ev) => handleRailKeydown(ctx, ev),
      handleFocusEscape: (ev) => handleFocusEscape(ctx, ev),
    };
  }

  function parseCapability(data) {
    const rawClis = data.researchClis;
    const rawResearchModels = data.researchModels;
    const rawResearchSetup = data.researchSetup;
    const rawModels = data.models;
    const rawEfforts = data.efforts;
    const isObj = (v) => v && typeof v === 'object' && !Array.isArray(v);
    return {
      mode: data.mode || 'off',
      enrolled: Boolean(data.enrolled),
      unlocked: Boolean(data.unlocked),
      sessions: Array.isArray(data.sessions) ? data.sessions : [],
      targets: Array.isArray(data.targets) ? data.targets : [],
      foremen: Array.isArray(data.foremen) ? data.foremen : [],
      foremenError: typeof data.foremenError === 'string' ? data.foremenError : '',
      hostError: typeof data.hostError === 'string' ? data.hostError : '',
      researchClis: isObj(rawClis) ? rawClis : {},
      researchModels: isObj(rawResearchModels) ? rawResearchModels : {},
      researchSetup: isObj(rawResearchSetup) ? rawResearchSetup : {},
      models: isObj(rawModels) ? rawModels : {},
      efforts: isObj(rawEfforts) ? rawEfforts : {},
    };
  }

  window.DASH_TERM_CHROME = Object.freeze({ isEmbedded, parseOpenParam, parseSessionParam, readLastSession, writeLastSession, parseOpenMessage, parseCapability, focusEscapeKey, requestParentFocus, sessionScopeLabel, statusBarSessionLabel, railSectionTag, fillBannerDiscText, collectChromeEls, createTermChrome });
})();

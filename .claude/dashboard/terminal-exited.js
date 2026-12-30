// SPDX-License-Identifier: Apache-2.0
// Exited session recovery and bulk pruning helpers for /terminal: universal Start fresh
// payloads and the rail footer Clear exited (N) inline confirmation popover.
(() => {
  'use strict';

  function deadSessions(sessions) {
    if (!Array.isArray(sessions)) return [];
    return sessions.filter((s) => Boolean(s && s.dead && typeof s.id === 'string' && s.id));
  }

  function buildStartFreshPayload(session) {
    if (!session || typeof session.repo !== 'string' || !session.repo) return null;
    const modals = window.DASH_TERM_MODALS;
    const kind = session.kind;
    const cli = session.cli;
    const mode = session.mode;
    const isAgent = Boolean(modals && modals.isValidAgentCli(cli));
    if (kind === 'foreman') {
      if (!isAgent) return null;
      const payload = { kind: 'foreman', repo: session.repo, cli, new: true };
      if (mode === 'auto' || (mode === 'yolo' && modals.supportsYoloMode(kind, cli))) {
        payload.mode = mode;
      }
      return payload;
    }
    if (kind === 'lane-fast') {
      if (!isAgent && cli !== 'shell-local') return null;
      const payload = { kind: 'lane-fast', repo: session.repo, cli };
      if (cli !== 'shell-local' && (mode === 'auto' || mode === 'yolo')) {
        payload.mode = mode;
      }
      return payload;
    }
    if (kind === 'lane-research') {
      if (!isAgent) return null;
      const payload = { kind: 'lane-research', repo: session.repo, cli };
      if (mode === 'auto' || mode === 'yolo') payload.mode = mode;
      return payload;
    }
    if (kind === 'shell-local' || kind === 'shell-host') {
      return { kind, repo: session.repo };
    }
    return null;
  }

  function canStartFresh(state, session) {
    return Boolean(state && state.unlocked && buildStartFreshPayload(session) !== null);
  }

  function clearExitedLabel(count) {
    return `Clear exited (${count})`;
  }

  function clearExitedHeading(count) {
    return `Remove ${count} exited session${count === 1 ? '' : 's'}?`;
  }

  function clearExitedExitText(session) {
    return session && Number.isInteger(session.exitStatus) ? `exit ${session.exitStatus}` : 'exited';
  }

  function formatPruneNotice(res) {
    const killed = Array.isArray(res && res.killed) ? res.killed : [];
    const skipped = Array.isArray(res && res.skipped) ? res.skipped : [];
    if (!skipped.length) return '';
    const reasons = [...new Set(skipped.map((item) => (
      item && typeof item.reason === 'string' && item.reason ? item.reason : 'skipped'
    )))];
    if (killed.length > 0) {
      return `Cleared ${killed.length} exited session${killed.length === 1 ? '' : 's'}; kept ${skipped.length} (${reasons.join(', ')}).`;
    }
    return `No exited sessions removed; kept ${skipped.length} (${reasons.join(', ')}).`;
  }

  function collectExitedEls(byId) {
    return {
      btnClearExited: byId('btn-clear-exited'),
      clearExitedPop: byId('clear-exited-pop'),
      clearExitedTitle: byId('clear-exited-title'),
      clearExitedList: byId('clear-exited-list'),
      btnClearExitedCancel: byId('btn-clear-exited-cancel'),
      btnClearExitedConfirm: byId('btn-clear-exited-confirm'),
    };
  }

  function createTermExited(deps) {
    const { els, state, actions } = deps;
    const startingFreshIds = new Set();
    let popOpen = false;
    let popIds = [];
    let pruning = false;

    function syncButtons() {
      if (els.btnClearExited) els.btnClearExited.disabled = pruning;
      if (els.btnClearExitedCancel) els.btnClearExitedCancel.disabled = pruning;
      if (els.btnClearExitedConfirm) els.btnClearExitedConfirm.disabled = pruning;
    }

    function renderPopover(list) {
      popIds = list.map((s) => s.id);
      if (els.clearExitedTitle) els.clearExitedTitle.textContent = clearExitedHeading(list.length);
      if (els.clearExitedList) {
        els.clearExitedList.textContent = '';
        for (const session of list) {
          const li = document.createElement('li');
          const name = document.createElement('span');
          name.textContent = window.DASH_TERM_UI.sessionNameWithSubtitle(session);
          const exit = document.createElement('span');
          exit.textContent = clearExitedExitText(session);
          li.append(name, exit);
          els.clearExitedList.appendChild(li);
        }
      }
      if (els.btnClearExitedConfirm) els.btnClearExitedConfirm.textContent = `Remove ${list.length}`;
      syncButtons();
    }

    function closePopover(restoreFocus) {
      if (!popOpen && (!els.clearExitedPop || els.clearExitedPop.hidden)) return;
      popOpen = false;
      popIds = [];
      if (els.clearExitedPop) els.clearExitedPop.hidden = true;
      if (els.btnClearExited) els.btnClearExited.setAttribute('aria-expanded', 'false');
      if (restoreFocus) {
        const target = els.btnClearExited && !els.btnClearExited.hidden ? els.btnClearExited : els.btnRailNew;
        actions.focusQuiet(target);
      }
    }

    function openPopover() {
      if (pruning || !state.unlocked || !els.clearExitedPop || !els.btnClearExited) return;
      const dead = deadSessions(state.sessions);
      if (!dead.length) return;
      popOpen = true;
      renderPopover(dead);
      els.clearExitedPop.hidden = false;
      els.btnClearExited.setAttribute('aria-expanded', 'true');
      actions.focusQuiet(els.btnClearExitedCancel);
    }

    function togglePopover() {
      if (popOpen) closePopover(true);
      else openPopover();
    }

    function syncClearExited() {
      if (!els.btnClearExited || !els.clearExitedPop) return;
      const dead = state.unlocked ? deadSessions(state.sessions) : [];
      if (!dead.length) {
        els.btnClearExited.hidden = true;
        els.btnClearExited.setAttribute('aria-expanded', 'false');
        closePopover(false);
        return;
      }
      els.btnClearExited.hidden = false;
      els.btnClearExited.textContent = clearExitedLabel(dead.length);
      syncButtons();
      if (popOpen) renderPopover(dead);
    }

    async function confirmPrune() {
      if (pruning || !popOpen || !popIds.length) return;
      const ids = popIds.slice();
      pruning = true;
      syncButtons();
      let res = null;
      let errMsg = '';
      try {
        res = await actions.postJson('/api/terms/prune', { sessionIds: ids });
      } catch (err) {
        errMsg = err && err.message ? err.message : 'Could not clear exited sessions.';
      }
      pruning = false;
      closePopover(false);
      if (errMsg) {
        syncClearExited();
        actions.showNotice(errMsg);
      } else {
        await actions.loadTerms();
        const note = formatPruneNotice(res);
        if (note) actions.showNotice(note);
      }
      const target = els.btnClearExited && !els.btnClearExited.hidden ? els.btnClearExited : els.btnRailNew;
      actions.focusQuiet(target);
    }

    async function startFresh(session) {
      if (!state.unlocked) return;
      const payload = buildStartFreshPayload(session);
      if (!payload) return;
      const key = session.id || `${session.kind}:${session.repo}`;
      if (startingFreshIds.has(key)) return;
      startingFreshIds.add(key);
      actions.renderChrome();
      let created;
      try {
        created = await actions.postJson('/api/terms', payload);
      } catch (err) {
        startingFreshIds.delete(key);
        actions.renderChrome();
        const fallback = session.kind === 'foreman'
          ? 'Could not start fresh Foreman.'
          : 'Could not start fresh session.';
        actions.showNotice(err && err.message ? err.message : fallback);
        return;
      }
      startingFreshIds.delete(key);
      if (!created || !created.id) {
        actions.renderChrome();
        actions.showNotice('Server returned no terminal session.');
        return;
      }
      if (!state.sessions.some((s) => s.id === created.id)) state.sessions.push(created);
      if (created.kind === 'foreman') window.DASH_TERM_MODALS.markForemanManaged(state, created);
      await actions.activateSession(created.id);
    }

    function wireEvents() {
      if (els.btnClearExited) els.btnClearExited.addEventListener('click', togglePopover);
      if (els.btnClearExitedCancel) els.btnClearExitedCancel.addEventListener('click', () => closePopover(true));
      if (els.btnClearExitedConfirm) els.btnClearExitedConfirm.addEventListener('click', confirmPrune);
      document.addEventListener('click', (ev) => {
        if (!popOpen) return;
        const t = ev.target;
        if (t && typeof t.closest === 'function' && t.closest('#clear-exited-pop, #btn-clear-exited')) return;
        closePopover(false);
      });
    }

    wireEvents();

    return {
      syncClearExited,
      openPopover,
      closePopover,
      isPopoverOpen: () => popOpen,
      handleEscape: () => {
        if (!popOpen) return false;
        closePopover(true);
        return true;
      },
      canStartFresh: (session) => canStartFresh(state, session),
      isStartingFresh: (session) => Boolean(session && startingFreshIds.has(session.id || `${session.kind}:${session.repo}`)),
      startFresh,
    };
  }

  window.DASH_TERM_EXITED = Object.freeze({
    deadSessions,
    buildStartFreshPayload,
    canStartFresh,
    clearExitedLabel,
    clearExitedHeading,
    clearExitedExitText,
    formatPruneNotice,
    collectExitedEls,
    createTermExited,
  });
})();

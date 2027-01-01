// SPDX-License-Identifier: Apache-2.0
// Cross-CLI Session History search rail panel for /terminal (Managed + admin/owner All repo toggle,
// capability-appropriate Open live / Resume / Start fresh with context / Copy prompt actions).
(() => {
  'use strict';

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function canToggleAllRepo(state) {
    return Boolean(state && state.me && (state.me.role === 'admin' || state.me.local === true));
  }

  function cliChipClass(cli) {
    if (cli === 'claude' || cli === 'codex' || cli === 'opencode' || cli === 'antigravity') {
      return `chip chip-cli-${cli}`;
    }
    return 'chip chip-muted';
  }

  function laneLabel(lane) {
    const map = {
      'lane-fast': 'Fast',
      'lane-research': 'Research',
      foreman: 'Foreman',
      'shell-local': 'Shell',
      local: 'Local',
    };
    return map[lane] || lane || 'Session';
  }

  function formatHistoryTime(iso, nowMs) {
    if (!iso) return '';
    const ts = Date.parse(iso);
    if (!Number.isFinite(ts) || ts <= 0) return '';
    const ref = Number.isFinite(nowMs) ? nowMs : Date.now();
    const diffSec = Math.max(0, Math.round((ref - ts) / 1000));
    if (diffSec < 60) return 'Active now';
    if (diffSec < 3600) return `${Math.floor(diffSec / 60)}m ago`;
    if (diffSec < 86400) return `${Math.floor(diffSec / 3600)}h ago`;
    return `${Math.floor(diffSec / 86400)}d ago`;
  }

  function buildSearchUrl({ repo, q, scope, limit }) {
    const params = new URLSearchParams();
    params.set('scope', scope === 'all' ? 'all' : 'managed');
    if (repo) params.set('repo', repo);
    if (q) params.set('q', q);
    if (Number.isInteger(limit) && limit > 0) params.set('limit', String(limit));
    return `/api/terms/history/search?${params.toString()}`;
  }

  function canStartFreshItem(item) {
    return buildFreshSessionPayload(null, item) !== null;
  }

  function capabilityActions(item) {
    const cap = (item && item.capability) || (item && item.status) || '';
    if (cap === 'live' || (item && item.live)) {
      return { actions: ['open-live', 'copy-prompt'], note: '' };
    }
    if (cap === 'folder-missing' || (item && item.folderMissing)) {
      return {
        actions: ['copy-prompt'],
        note: `Original folder is missing: ${(item && item.worktree) || '(unknown)'}`,
      };
    }
    const freshOk = canStartFreshItem(item);
    if (cap === 'resumable' || (item && item.resumable)) {
      return { actions: freshOk ? ['resume', 'start-fresh', 'copy-prompt'] : ['resume', 'copy-prompt'], note: '' };
    }
    if (!freshOk) {
      return {
        actions: ['copy-prompt'],
        note: 'Start fresh is unavailable for this session type; copy the prompt instead.',
      };
    }
    const note = item && item.lane === 'lane-research'
      ? 'Research lane starts fresh; native resume is unavailable.'
      : 'Native resume is unavailable for this session; start fresh with context.';
    return { actions: ['start-fresh', 'copy-prompt'], note };
  }

  function buildPromptCopyText(item) {
    if (!item) return '';
    const lines = [`Continue context from ${item.cli || 'session'} (${laneLabel(item.lane)} · ${item.project || ''}):`];
    if (item.title) lines.push(`Task: ${item.title}`);
    if (item.snippet && item.snippet !== item.title) lines.push(`Recent context: ${item.snippet}`);
    if (item.worktree) lines.push(`Worktree: ${item.worktree}`);
    return lines.join('\n');
  }

  function buildFreshSessionPayload(state, item) {
    if (!item || !item.project) return null;
    const exited = window.DASH_TERM_EXITED;
    if (!exited || typeof exited.buildStartFreshPayload !== 'function') return null;
    const kind = item.lane === 'local' ? 'lane-fast' : item.lane;
    const payload = exited.buildStartFreshPayload({ kind, repo: item.project, cli: item.cli });
    if (!payload) return null;
    const modals = window.DASH_TERM_MODALS;
    if (payload.kind === 'lane-research' && modals && typeof modals.researchModelForRepo === 'function') {
      const configuredCli = typeof modals.researchCliForRepo === 'function'
        ? modals.researchCliForRepo(state, item.project)
        : null;
      const model = modals.researchModelForRepo(state, item.project);
      if (configuredCli === payload.cli && model) payload.model = model;
    }
    return payload;
  }

  function collectHistorySearchEls(byId) {
    return {
      btnRailHistory: byId('btn-rail-history'),
      srailHist: byId('srail-hist'),
      srailHistClose: byId('srail-hist-close'),
      srailHistSearch: byId('srail-hist-search'),
      srailHistManaged: byId('srail-hist-managed'),
      srailHistAll: byId('srail-hist-all'),
      srailHistErr: byId('srail-hist-err'),
      srailHistList: byId('srail-hist-list'),
    };
  }

  function createHistorySearch(deps) {
    const { els, state, actions } = deps;
    let open = false;
    let scope = 'managed';
    let query = '';
    let items = [];
    let loading = false;
    let error = '';
    let reqSeq = 0;
    let meRequested = false;
    const busyRefs = new Set();

    function syncScopeButtons() {
      const allowAll = canToggleAllRepo(state);
      if (!allowAll && scope === 'all') scope = 'managed';
      if (els.srailHistAll) els.srailHistAll.hidden = !allowAll;
      if (els.srailHistManaged) {
        const active = scope === 'managed';
        els.srailHistManaged.classList.toggle('active', active);
        els.srailHistManaged.setAttribute('aria-pressed', String(active));
      }
      if (els.srailHistAll) {
        const active = scope === 'all';
        els.srailHistAll.classList.toggle('active', active);
        els.srailHistAll.setAttribute('aria-pressed', String(active));
      }
    }

    function render() {
      if (!els.srailHist) return;
      if (els.btnRailHistory) {
        els.btnRailHistory.hidden = !state.unlocked;
        els.btnRailHistory.setAttribute('aria-expanded', String(open && state.unlocked));
      }
      els.srailHist.hidden = !(open && state.unlocked);
      if (!open || !state.unlocked) return;

      syncScopeButtons();
      if (els.srailHistErr) {
        els.srailHistErr.textContent = error;
        els.srailHistErr.hidden = !error;
      }
      if (!els.srailHistList) return;
      els.srailHistList.textContent = '';
      if (loading) {
        els.srailHistList.append(h(document, 'div', 'srail-hist-empty', 'Searching sessions…'));
        return;
      }
      if (!items.length) {
        els.srailHistList.append(h(document, 'div', 'srail-hist-empty', error ? '' : 'No matching sessions.'));
        return;
      }
      for (const item of items) {
        const card = h(document, 'div', 'srail-hist-item');
        card.dataset.historyRef = item.ref || '';
        const top = h(document, 'div', 'srail-hist-top');
        const chip = h(document, 'span', cliChipClass(item.cli), `${item.cli || 'session'} · ${laneLabel(item.lane)}`);
        const time = h(document, 'span', 'srail-hist-time', item.live ? 'Active now' : formatHistoryTime(item.lastSeen));
        top.append(chip, time);

        const title = h(document, 'div', 'srail-hist-title', item.title || item.project || item.ref);
        card.append(top, title);

        if (item.snippet && item.snippet !== item.title) {
          card.append(h(document, 'div', 'srail-hist-snippet', item.snippet));
        }

        const cap = capabilityActions(item);
        if (cap.note) card.append(h(document, 'div', 'srail-hist-note', cap.note));

        const acts = h(document, 'div', 'srail-hist-acts');
        const busy = busyRefs.has(item.ref);
        for (const kind of cap.actions) {
          if (kind === 'open-live') {
            const btn = h(document, 'button', 'tbtn btn-pri', 'Open live');
            btn.type = 'button';
            btn.disabled = busy || !item.liveSessionId;
            btn.addEventListener('click', () => openLive(item));
            acts.append(btn);
          } else if (kind === 'resume') {
            const btn = h(document, 'button', 'tbtn btn-ok', 'Resume');
            btn.type = 'button';
            btn.disabled = busy;
            btn.addEventListener('click', () => resumeItem(item));
            acts.append(btn);
          } else if (kind === 'start-fresh') {
            const btn = h(document, 'button', 'tbtn', 'Start fresh with context');
            btn.type = 'button';
            btn.disabled = busy;
            btn.addEventListener('click', () => startFreshWithContext(item));
            acts.append(btn);
          } else if (kind === 'copy-prompt') {
            const btn = h(document, 'button', 'tbtn', 'Copy prompt');
            btn.type = 'button';
            btn.addEventListener('click', () => copyPrompt(item));
            acts.append(btn);
          }
        }
        card.append(acts);
        els.srailHistList.append(card);
      }
    }

    async function runSearch() {
      if (!open || !state.unlocked || state.unloading) return;
      const seq = (reqSeq += 1);
      loading = true;
      error = '';
      render();
      const url = buildSearchUrl({ q: query, scope });
      try {
        const res = await actions.fetchJson(url);
        if (seq !== reqSeq || !open || !state.unlocked || state.unloading) return;
        items = Array.isArray(res && res.items) ? res.items : [];
        error = '';
      } catch (err) {
        if (seq !== reqSeq || !open || !state.unlocked || state.unloading) return;
        items = [];
        error = err && err.message ? err.message : 'Could not search session history.';
      }
      loading = false;
      render();
    }

    async function ensureMe() {
      if (state.me || state.meLoading || meRequested || typeof actions.loadMe !== 'function') return;
      meRequested = true;
      try {
        await actions.loadMe();
      } catch {
        // loadMe records state.meError; keep All repo hidden.
      }
      if (open && state.unlocked && !state.unloading) syncScopeButtons();
    }

    async function openLive(item) {
      if (!item || !item.liveSessionId || !state.unlocked) return;
      const seq = reqSeq;
      if (!state.sessions.some((s) => s.id === item.liveSessionId)) {
        await actions.loadTerms();
        if (!open || !state.unlocked || state.unloading || seq !== reqSeq) return;
      }
      await actions.activateSession(item.liveSessionId);
    }

    function finishBusy(ref, seq) {
      busyRefs.delete(ref);
      if (!open || !state.unlocked || state.unloading) return false;
      if (seq !== reqSeq) {
        if (!loading && items.some((it) => it.ref === ref)) render();
        return false;
      }
      return true;
    }

    async function resumeItem(item) {
      if (!item || !item.ref || busyRefs.has(item.ref) || !state.unlocked) return;
      const seq = reqSeq;
      busyRefs.add(item.ref);
      error = '';
      render();
      try {
        const session = await actions.postJson(`/api/terms/history/${encodeURIComponent(item.ref)}/resume`, {});
        if (!finishBusy(item.ref, seq)) return;
        if (!session || !session.id) {
          error = 'Server returned no resumed session.';
          render();
          return;
        }
        if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
        await actions.activateSession(session.id);
      } catch (err) {
        if (!finishBusy(item.ref, seq)) return;
        error = err && err.message ? err.message : 'Could not resume session.';
        render();
      }
    }

    async function startFreshWithContext(item) {
      if (!item || !state.unlocked || busyRefs.has(item.ref)) return;
      const payload = buildFreshSessionPayload(state, item);
      if (!payload) {
        error = item.project
          ? 'Cannot start fresh session for this lane or CLI.'
          : 'Cannot start fresh session: missing project name.';
        render();
        return;
      }
      const seq = reqSeq;
      const prompt = buildPromptCopyText(item);
      busyRefs.add(item.ref);
      error = '';
      render();
      try {
        const session = await actions.postJson('/api/terms', payload);
        if (!finishBusy(item.ref, seq)) return;
        if (!session || !session.id) {
          error = 'Server returned no terminal session.';
          render();
          return;
        }
        if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
        const copied = prompt && window.DASH_TERM_PASTE
          ? await window.DASH_TERM_PASTE.writeClipboardText(prompt)
          : false;
        if (!open || !state.unlocked || state.unloading || seq !== reqSeq) return;
        await actions.activateSession(session.id);
        if (!state.unlocked || state.unloading) return;
        const started = copied ? 'Started fresh session and copied context prompt.' : 'Started fresh session.';
        const fault = window.DASH_TERM_STATE.startFault(session);
        actions.showNotice(fault ? `${started} ${fault}` : started, session.id, Boolean(fault));
      } catch (err) {
        if (!finishBusy(item.ref, seq)) return;
        error = err && err.message ? err.message : 'Could not start fresh session.';
        render();
      }
    }

    async function copyPrompt(item) {
      const prompt = buildPromptCopyText(item);
      if (!prompt || !window.DASH_TERM_PASTE) return;
      const ok = await window.DASH_TERM_PASTE.writeClipboardText(prompt);
      if (!state.unlocked || state.unloading) return;
      actions.showNotice(ok ? 'Copied context prompt.' : 'Clipboard write is unavailable.', null, !ok);
    }

    function openPanel() {
      if (!state.unlocked) return;
      open = true;
      render();
      ensureMe();
      runSearch();
      if (els.srailHistSearch) actions.focusQuiet(els.srailHistSearch);
    }

    function closePanel(restoreFocus) {
      if (!open) return false;
      open = false;
      reqSeq += 1;
      loading = false;
      render();
      if (restoreFocus && els.btnRailHistory && !els.btnRailHistory.hidden) {
        actions.focusQuiet(els.btnRailHistory);
      }
      return true;
    }

    function reset() {
      open = false;
      scope = 'managed';
      query = '';
      items = [];
      loading = false;
      error = '';
      reqSeq += 1;
      meRequested = false;
      busyRefs.clear();
      if (els.srailHistSearch) els.srailHistSearch.value = '';
      render();
    }

    function wire() {
      if (els.btnRailHistory) {
        els.btnRailHistory.addEventListener('click', () => {
          if (open) closePanel(true);
          else openPanel();
        });
      }
      if (els.srailHistClose) els.srailHistClose.addEventListener('click', () => closePanel(true));
      if (els.srailHistSearch) {
        els.srailHistSearch.addEventListener('input', () => {
          query = els.srailHistSearch.value;
          runSearch();
        });
      }
      if (els.srailHistManaged) {
        els.srailHistManaged.addEventListener('click', () => {
          if (scope === 'managed') return;
          scope = 'managed';
          syncScopeButtons();
          runSearch();
        });
      }
      if (els.srailHistAll) {
        els.srailHistAll.addEventListener('click', () => {
          if (!canToggleAllRepo(state) || scope === 'all') return;
          scope = 'all';
          syncScopeButtons();
          runSearch();
        });
      }
    }

    wire();

    return {
      sync: render,
      open: openPanel,
      close: closePanel,
      reset,
      isOpen: () => open,
      handleEscape: () => closePanel(true),
    };
  }

  window.DASH_TERM_HISTORY_SEARCH = Object.freeze({
    canToggleAllRepo,
    cliChipClass,
    laneLabel,
    formatHistoryTime,
    buildSearchUrl,
    capabilityActions,
    buildPromptCopyText,
    buildFreshSessionPayload,
    collectHistorySearchEls,
    createHistorySearch,
  });
})();

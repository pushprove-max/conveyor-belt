// SPDX-License-Identifier: Apache-2.0
// Per-project collapse state and collapsed-heading notifications for the /terminal session rail.
(() => {
  'use strict';

  const COLLAPSED_REPOS_KEY = 'conveyor-terminal-collapsed-repos-1';

  function readCollapsedRepos() {
    try {
      const raw = window.localStorage.getItem(COLLAPSED_REPOS_KEY);
      if (!raw) return new Set();
      const arr = JSON.parse(raw);
      return Array.isArray(arr) ? new Set(arr.filter((v) => typeof v === 'string' && v)) : new Set();
    } catch {
      return new Set();
    }
  }

  function writeCollapsedRepos(set) {
    try {
      window.localStorage.setItem(COLLAPSED_REPOS_KEY, JSON.stringify([...set]));
    } catch { /* Private storage can be unavailable. */ }
  }

  function ensureCollapsedRepos(state) {
    if (!(state.collapsedRepos instanceof Set)) {
      state.collapsedRepos = readCollapsedRepos();
    }
    return state.collapsedRepos;
  }

  function isCollapsed(state, repo) {
    return ensureCollapsedRepos(state).has(repo);
  }

  function collapsedList(state) {
    return [...ensureCollapsedRepos(state)].sort();
  }

  function toggleCollapsed(state, repo) {
    const set = ensureCollapsedRepos(state);
    const next = !set.has(repo);
    if (next) set.add(repo);
    else set.delete(repo);
    writeCollapsedRepos(set);
    return next;
  }

  function countRepoNotifications(state, list, effectiveStatus) {
    const resolve = window.DASH_TERM_STATUS.displayAgent;
    const isUnread = window.DASH_TERM_STATUS.isDoneUnread;
    const waitingIds = [];
    let working = false;
    let background = 0;
    let done = 0;
    for (const session of list) {
      const entry = state.tabs.get(session.id);
      const agent = resolve(session, entry, effectiveStatus(session, entry));
      if (!agent) continue;
      if (agent.state === 'waiting') waitingIds.push(session.id);
      else if (isUnread(session, agent)) done += 1;
      if (agent.state === 'working') working = true;
      if (window.DASH_TERM_STATUS.backgroundStyle(session.agentBackground, agent.state)) background += session.agentBackground;
    }
    const waiting = waitingIds.length;
    const status = waiting ? 'waiting' : working ? 'working' : done ? 'done' : 'idle';
    return { total: list.length, waiting, done, waitingIds, status, background };
  }

  function collapsedAriaLabel(repo, counts) {
    const parts = [repo, 'collapsed'];
    if (counts.waiting > 0) parts.push(`${counts.waiting} waiting`);
    if (counts.done > 0) parts.push(`${counts.done} finished`);
    return parts.join(', ');
  }

  function makeBadge(kind, dotClass, count) {
    const badge = document.createElement('span');
    badge.className = `srail-badge ${kind}`;
    const dot = document.createElement('span');
    dot.className = `dot ${dotClass}`;
    dot.setAttribute('aria-hidden', 'true');
    const num = document.createElement('span');
    num.textContent = String(count);
    badge.append(dot, num);
    return badge;
  }

  function syncToggle(btn, ctx, repo, list, effectiveStatus) {
    const collapsed = isCollapsed(ctx.state, repo);
    btn.setAttribute('aria-expanded', String(!collapsed));
    const arrow = document.createElement('span');
    arrow.className = 'srail-arrow';
    arrow.setAttribute('aria-hidden', 'true');
    arrow.textContent = collapsed ? '▸' : '▾';
    const name = document.createElement('span');
    name.className = 'srail-name';
    name.textContent = repo;
    const nodes = [arrow, name];
    if (collapsed) {
      const counts = countRepoNotifications(ctx.state, list, effectiveStatus);
      const countEl = document.createElement('span');
      countEl.className = 'srail-count';
      countEl.textContent = ` (${counts.total})`;
      name.appendChild(countEl);
      if (counts.waiting > 0 || counts.done > 0) {
        const badges = document.createElement('span');
        badges.className = 'srail-badges';
        badges.setAttribute('aria-hidden', 'true');
        if (counts.waiting > 0) badges.appendChild(makeBadge('is-waiting', 'dot-warn dot-waiting', counts.waiting));
        if (counts.done > 0) badges.appendChild(makeBadge('is-done', 'dot-done', counts.done));
        nodes.push(badges);
      }
      btn.setAttribute('aria-label', collapsedAriaLabel(repo, counts));
    } else {
      btn.removeAttribute('aria-label');
    }
    if (!ctx.state.phoneLayout) {
      const tag = document.createElement('span');
      tag.className = 'srail-tag';
      tag.textContent = window.DASH_TERM_CHROME.railSectionTag(list);
      nodes.push(tag);
    }
    btn.replaceChildren(...nodes);
  }

  function fillHead(head, ctx, repo, list, groupCount, effectiveStatus, onToggle) {
    let btn = head.querySelector('.srail-toggle');
    if (!btn) {
      if (groupCount > 1) head.appendChild(window.DASH_TERM_STATUS.railGrip(ctx, repo));
      btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'srail-toggle';
      btn.dataset.railKey = 'toggle:' + repo;
      btn.addEventListener('click', (ev) => {
        ev.stopPropagation();
        if (ctx.state.railDrag) return;
        toggleCollapsed(ctx.state, repo);
        if (onToggle) onToggle();
      });
      head.appendChild(btn);
    }
    syncToggle(btn, ctx, repo, list, effectiveStatus);
  }

  function refreshHead(ctx, repo, effectiveStatus) {
    if (!isCollapsed(ctx.state, repo)) return;
    const sec = [...ctx.els.srailList.querySelectorAll('.srail-sec')].find((el) => el.dataset.repo === repo);
    if (!sec) return;
    const list = window.DASH_TERM_STATE.groupSessionsByRepo(ctx.state).get(repo);
    const head = sec.querySelector('.srail-head');
    if (!list || !head) return;
    fillHead(head, ctx, repo, list, null, effectiveStatus, null);
  }

  window.DASH_TERM_RAIL = Object.freeze({
    COLLAPSED_REPOS_KEY,
    isCollapsed,
    collapsedList,
    toggleCollapsed,
    countRepoNotifications,
    collapsedAriaLabel,
    fillHead,
    refreshHead,
  });
})();

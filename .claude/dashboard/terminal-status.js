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
    if (!agent) return { dot };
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
    if (agent.state === 'waiting') container.classList.add('is-waiting');
    return { dot, state };
  }

  function subtitle(el, session, state) {
    el.textContent = window.DASH_TERM_UI.sessionCliLabel(session);
    if (state) el.append(' · ', state);
  }

  window.DASH_TERM_STATUS = Object.freeze({ marker, subtitle });
})();

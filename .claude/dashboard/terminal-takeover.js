// SPDX-License-Identifier: Apache-2.0
// The Take over dialog of /terminal: a Foreman that runs in another terminal moves to this page.
// Loaded before terminal-modals.js, which gives its functions to the page.
(() => {
  'use strict';

  function collectTakeoverEls(byId) {
    return {
      modalTakeover: byId('modal-takeover'),
      formTakeover: byId('form-takeover'),
      takeoverTitle: byId('takeover-title'),
      takeoverClose: byId('takeover-close'),
      takeoverCancel: byId('takeover-cancel'),
      takeoverSubmit: byId('takeover-submit'),
      takeoverCli: byId('takeover-cli'),
      takeoverError: byId('takeover-error'),
    };
  }

  function populateTakeoverCliOptions(ctx) {
    const sel = ctx.els.takeoverCli;
    sel.textContent = '';
    for (const item of window.DASH_TERM_UI.CLI_OPTIONS) {
      if (item.value === 'shell-local') continue;
      const opt = document.createElement('option');
      opt.value = item.value;
      opt.textContent = item.label;
      sel.appendChild(opt);
    }
  }

  // open: the blocked card of Needs You ({repo, card}) that the Foreman looks at first.
  function openTakeoverModal(ctx, fm, open = null) {
    const { els, state, actions } = ctx;
    if (!fm || !fm.repo) return;
    if (!els.takeoverCli.options.length) populateTakeoverCliOptions(ctx);
    state.takeoverRepo = open ? open.repo : fm.repo;
    state.takeoverOpen = open;
    const label = fm.group && Array.isArray(fm.projects) ? fm.projects.join(', ') : fm.repo;
    actions.setText(els.takeoverTitle, `Take over ${label} Foreman?`);
    actions.setErr(els.takeoverError, '');
    els.takeoverSubmit.disabled = false;
    actions.setModalState(els.modalTakeover, true, els.takeoverCli);
  }

  async function handleTakeoverSubmit(ctx, ev) {
    ev.preventDefault();
    const { els, state, actions } = ctx;
    const { buildNewPayload, markForemanManaged } = window.DASH_TERM_MODALS;
    const repo = state.takeoverRepo;
    if (!repo) return;
    actions.setErr(els.takeoverError, '');
    const cli = els.takeoverCli.value;
    els.takeoverSubmit.disabled = true;
    let session;
    try {
      session = await actions.postJson('/api/terms', { ...buildNewPayload('foreman', repo, cli, 'auto', '', '', state.takeoverOpen), takeover: true });
    } catch (err) {
      actions.setErr(els.takeoverError, err && err.message ? err.message : 'Could not take over Foreman.');
      els.takeoverSubmit.disabled = false;
      return;
    }
    els.takeoverSubmit.disabled = false;
    if (!session || !session.id) {
      actions.setErr(els.takeoverError, 'Server returned no terminal session.');
      return;
    }
    if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
    markForemanManaged(state, session);
    actions.setModalState(els.modalTakeover, false);
    await actions.activateSession(session.id);
  }

  window.DASH_TERM_TAKEOVER = Object.freeze({ collectTakeoverEls, openTakeoverModal, handleTakeoverSubmit });
})();

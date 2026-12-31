// SPDX-License-Identifier: Apache-2.0
// Continue in… editable CLI handoff dialog for /terminal (POST /api/terms/<id>/handoff preview & launch).
(() => {
  'use strict';

  const CLI_LABELS = Object.freeze({
    claude: 'Claude',
    codex: 'Codex',
    opencode: 'OpenCode',
    antigravity: 'Antigravity',
  });
  const CLI_ORDER = ['codex', 'claude', 'opencode', 'antigravity'];

  function defaultTargetCli(sourceCli) {
    const src = String(sourceCli || '').toLowerCase();
    for (const cli of CLI_ORDER) {
      if (cli !== src) return cli;
    }
    return 'codex';
  }

  function defaultTargetLane(session) {
    return session && session.kind === 'lane-research' ? 'lane-research' : 'lane-fast';
  }

  function buildHandoffBody({ targetCli, targetLane, preview, brief }) {
    const body = { targetCli, preview: Boolean(preview) };
    if (targetLane === 'lane-fast' || targetLane === 'lane-research') body.targetLane = targetLane;
    if (typeof brief === 'string' && !preview) body.brief = brief;
    return body;
  }

  function handoffBlockedReason(session, agentState) {
    if (!session) return 'Select an active session to continue.';
    if (session.dead) return 'Ended sessions cannot be handed off. Use Session History to resume or start fresh.';
    if (session.kind === 'shell-host' || (typeof session.id === 'string' && session.id.startsWith('host-'))) {
      return 'Handoff is not supported for remote sessions.';
    }
    if (agentState === 'working') {
      return 'Source session is busy; wait until the active turn finishes before handing off.';
    }
    return '';
  }

  function collectHandoffEls(byId) {
    return {
      modalHandoff: byId('modal-handoff'),
      formHandoff: byId('form-handoff'),
      handoffClose: byId('handoff-close'),
      handoffCancel: byId('handoff-cancel'),
      handoffCli: byId('handoff-cli'),
      handoffLane: byId('handoff-lane'),
      handoffChip: byId('handoff-target-chip'),
      handoffMeta: byId('handoff-meta'),
      handoffWarnings: byId('handoff-warnings'),
      handoffBlocked: byId('handoff-blocked'),
      handoffBrief: byId('handoff-brief'),
      handoffRefresh: byId('handoff-refresh'),
      handoffError: byId('handoff-error'),
      handoffSubmit: byId('handoff-submit'),
    };
  }

  function createTermHandoff(deps) {
    const { els, state, actions, agentStateOf } = deps;
    let sourceId = null;
    let modalSeq = 0;
    let loading = false;
    let submitting = false;
    let briefDirty = false;
    let blockedMsg = '';

    function sessionOf(id) {
      return state.sessions.find((s) => s.id === id) || null;
    }

    function currentTargetCli() {
      return (els.handoffCli && els.handoffCli.value) || 'codex';
    }

    function currentTargetLane() {
      return (els.handoffLane && els.handoffLane.value) || 'lane-fast';
    }

    function syncTargetLabels() {
      const cli = currentTargetCli();
      const label = CLI_LABELS[cli] || cli;
      if (els.handoffChip) {
        els.handoffChip.textContent = `Target: ${label}`;
        els.handoffChip.className = `chip chip-cli-${cli}`;
      }
      if (els.handoffSubmit) {
        els.handoffSubmit.textContent = submitting ? 'Opening…' : `Open in ${label}`;
        els.handoffSubmit.disabled = Boolean(loading || submitting || blockedMsg);
      }
      if (els.handoffBlocked) {
        els.handoffBlocked.textContent = blockedMsg;
        els.handoffBlocked.hidden = !blockedMsg;
      }
      if (els.handoffRefresh) els.handoffRefresh.disabled = Boolean(loading || submitting || !sourceId);
    }

    function showWarnings(list) {
      if (!els.handoffWarnings) return;
      const clean = Array.isArray(list) ? list.filter((w) => typeof w === 'string' && w.trim()) : [];
      if (!clean.length) {
        els.handoffWarnings.hidden = true;
        els.handoffWarnings.textContent = '';
        return;
      }
      els.handoffWarnings.textContent = clean.join(' ');
      els.handoffWarnings.hidden = false;
    }

    function showMeta(packet) {
      if (!els.handoffMeta) return;
      if (!packet) {
        els.handoffMeta.textContent = '';
        return;
      }
      const parts = [];
      if (packet.repo) parts.push(`Project: ${packet.repo}`);
      if (packet.gitSha) parts.push(`SHA: ${String(packet.gitSha).slice(0, 12)}`);
      const changed = Array.isArray(packet.changedFiles) ? packet.changedFiles.length : 0;
      parts.push(`${changed} changed file${changed === 1 ? '' : 's'}`);
      els.handoffMeta.textContent = parts.join(' · ');
    }

    function isModalAlive(seq) {
      return seq === modalSeq && state.openModal === els.modalHandoff && state.unlocked && !state.unloading;
    }

    async function loadPreview(preserveBrief) {
      if (!sourceId || !state.unlocked) return;
      const seq = (modalSeq += 1);
      loading = true;
      actions.setErr(els.handoffError, '');
      syncTargetLabels();
      const body = buildHandoffBody({
        targetCli: currentTargetCli(),
        targetLane: currentTargetLane(),
        preview: true,
      });
      try {
        const res = await actions.postJson(`/api/terms/${encodeURIComponent(sourceId)}/handoff`, body);
        if (!isModalAlive(seq)) return;
        showMeta(res && res.packet);
        showWarnings(res && res.warnings);
        if ((!preserveBrief || !briefDirty) && els.handoffBrief) {
          els.handoffBrief.value = (res && typeof res.brief === 'string') ? res.brief : '';
          briefDirty = false;
        }
        blockedMsg = handoffBlockedReason(sessionOf(sourceId), agentStateOf(sourceId));
      } catch (err) {
        if (!isModalAlive(seq)) return;
        actions.setErr(els.handoffError, err && err.message ? err.message : 'Could not prepare handoff preview.');
      }
      loading = false;
      syncTargetLabels();
    }

    function open(sid, opener) {
      if (!state.unlocked || !els.modalHandoff) return;
      modalSeq += 1;
      const session = sessionOf(sid || state.activeId);
      sourceId = session ? session.id : null;
      briefDirty = false;
      loading = false;
      submitting = false;
      blockedMsg = handoffBlockedReason(session, sourceId ? agentStateOf(sourceId) : null);
      if (els.handoffCli) els.handoffCli.value = defaultTargetCli(session && session.cli);
      if (els.handoffLane) els.handoffLane.value = defaultTargetLane(session);
      if (els.handoffBrief) els.handoffBrief.value = '';
      showMeta(null);
      showWarnings([]);
      actions.setErr(els.handoffError, '');
      actions.setModalState(els.modalHandoff, true, els.handoffCli, opener);
      syncTargetLabels();
      if (session && !session.dead && session.kind !== 'shell-host' && !session.id.startsWith('host-')) {
        loadPreview(false);
      }
    }

    async function handleSubmit(ev) {
      ev.preventDefault();
      if (!sourceId || loading || submitting || blockedMsg || !state.unlocked) return;
      const session = sessionOf(sourceId);
      const liveBlock = handoffBlockedReason(session, agentStateOf(sourceId));
      if (liveBlock) {
        blockedMsg = liveBlock;
        syncTargetLabels();
        return;
      }
      const seq = (modalSeq += 1);
      submitting = true;
      actions.setErr(els.handoffError, '');
      syncTargetLabels();
      const body = buildHandoffBody({
        targetCli: currentTargetCli(),
        targetLane: currentTargetLane(),
        preview: false,
        brief: els.handoffBrief ? els.handoffBrief.value : '',
      });
      try {
        const res = await actions.postJson(`/api/terms/${encodeURIComponent(sourceId)}/handoff`, body);
        if (!isModalAlive(seq)) return;
        submitting = false;
        const created = res && res.session;
        if (!created || !created.id) {
          actions.setErr(els.handoffError, 'Server returned no target session.');
          syncTargetLabels();
          return;
        }
        if (!state.sessions.some((s) => s.id === created.id)) state.sessions.push(created);
        actions.setModalState(els.modalHandoff, false);
        await actions.activateSession(created.id);
        if (seq !== modalSeq || !state.unlocked || state.unloading) return;
        if (res.sourceClosed) {
          await actions.loadTerms();
          if (seq !== modalSeq || !state.unlocked || state.unloading) return;
        }
        if (res.staged === false || res.stageError) {
          actions.showNotice(
            res.stageError ? `Opened ${created.label || created.id}, but brief was not staged: ${res.stageError}` : 'Opened session, but brief was not staged.',
            created.id,
            true,
          );
        } else if (Array.isArray(res.warnings) && res.warnings.length) {
          actions.showNotice(res.warnings.join(' '), created.id);
        }
      } catch (err) {
        if (!isModalAlive(seq)) return;
        submitting = false;
        actions.setErr(els.handoffError, err && err.message ? err.message : 'Could not hand off session.');
        syncTargetLabels();
      }
    }

    function wire() {
      if (els.handoffClose) els.handoffClose.addEventListener('click', () => actions.setModalState(els.modalHandoff, false));
      if (els.handoffCancel) els.handoffCancel.addEventListener('click', () => actions.setModalState(els.modalHandoff, false));
      if (els.handoffCli) els.handoffCli.addEventListener('change', () => { syncTargetLabels(); loadPreview(true); });
      if (els.handoffLane) els.handoffLane.addEventListener('change', () => { syncTargetLabels(); loadPreview(true); });
      if (els.handoffBrief) els.handoffBrief.addEventListener('input', () => { briefDirty = true; });
      if (els.handoffRefresh) els.handoffRefresh.addEventListener('click', () => { briefDirty = false; loadPreview(false); });
      if (els.formHandoff) els.formHandoff.addEventListener('submit', handleSubmit);
    }

    wire();

    return { open, syncTargetLabels };
  }

  window.DASH_TERM_HANDOFF = Object.freeze({
    CLI_LABELS,
    defaultTargetCli,
    defaultTargetLane,
    buildHandoffBody,
    handoffBlockedReason,
    collectHandoffEls,
    createTermHandoff,
  });
})();

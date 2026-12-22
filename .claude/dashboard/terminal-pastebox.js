// SPDX-License-Identifier: Apache-2.0
// Paste box fallback dialog for /terminal (#3969): opens when the browser refuses or lacks
// clipboard read access so users can paste or type text/images without clipboard permissions.
(() => {
  'use strict';

  const NO_CLIPBOARD_REASON = 'this browser gives no clipboard access';
  const SESSION_DISCONNECTED_ERR = 'The session is not connected.';

  function formatPasteReason(err) {
    if (typeof err === 'string') return err.trim() || 'unknown error';
    if (err && typeof err === 'object') {
      const name = typeof err.name === 'string' ? err.name.trim() : '';
      const message = typeof err.message === 'string' ? err.message.trim() : '';
      if (name && message) return `${name}: ${message}`;
      if (name) return name;
      if (message) return message;
    }
    return 'unknown error';
  }

  function collectPasteBoxEls(byId) {
    return {
      modalPaste: byId('modal-paste'),
      formPaste: byId('form-paste'),
      pasteClose: byId('paste-close'),
      pasteCancel: byId('paste-cancel'),
      pasteSubmit: byId('paste-submit'),
      pasteReason: byId('paste-reason'),
      pasteInput: byId('paste-input'),
      pasteError: byId('paste-error'),
    };
  }

  function syncPasteSubmit(ctx) {
    ctx.els.pasteSubmit.disabled = !ctx.els.pasteInput.value;
  }

  function clearPasteBox(ctx) {
    const { els, ui, actions } = ctx;
    ui.pasteSessionId = null;
    els.pasteInput.value = '';
    actions.setText(els.pasteReason, '');
    actions.setErr(els.pasteError, '');
    els.pasteSubmit.disabled = true;
  }

  function connectedTargetEntry(ctx) {
    const ui = window.DASH_TERM_UI;
    const { state } = ctx;
    const targetId = ctx.ui.pasteSessionId;
    if (!targetId || state.unloading || !state.unlocked || state.activeId !== targetId) return null;
    const entry = state.tabs.get(targetId) || null;
    if (!entry || entry.disposed || !ui.isEntryConnected(entry) || !entry.adapter) return null;
    return entry;
  }

  function openPasteBox(ctx, sessionId, err) {
    const { els, ui, actions } = ctx;
    ui.pasteSessionId = sessionId;
    els.pasteInput.value = '';
    actions.setText(els.pasteReason, `Reason: ${formatPasteReason(err)}`);
    actions.setErr(els.pasteError, '');
    syncPasteSubmit(ctx);
    actions.setModalState(els.modalPaste, true, els.pasteInput);
  }

  function sendTextFromPasteBox(ctx, text, keepInField) {
    const { els, actions } = ctx;
    const entry = connectedTargetEntry(ctx);
    if (!entry) {
      if (keepInField) {
        els.pasteInput.value = text;
        syncPasteSubmit(ctx);
      }
      actions.setErr(els.pasteError, SESSION_DISCONNECTED_ERR);
      return;
    }
    actions.setModalState(els.modalPaste, false);
    entry.adapter.paste(text);
  }

  function handlePasteBoxPaste(ctx, ev) {
    const paste = window.DASH_TERM_PASTE;
    const { els, state, actions } = ctx;
    if (state.openModal !== els.modalPaste) return;
    const imgMatch = paste.findClipboardImageItem(ev.clipboardData);
    if (imgMatch) {
      ev.preventDefault();
      ev.stopPropagation();
      const blob = imgMatch.item.getAsFile();
      if (!blob) return;
      const entry = connectedTargetEntry(ctx);
      if (!entry) {
        actions.setErr(els.pasteError, SESSION_DISCONNECTED_ERR);
        return;
      }
      actions.setModalState(els.modalPaste, false);
      paste.uploadAndPasteImage(ctx, entry, blob, imgMatch.type);
      return;
    }
    const raw = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
      ? ev.clipboardData.getData('text/plain')
      : '';
    if (!raw) return;
    ev.preventDefault();
    ev.stopPropagation();
    sendTextFromPasteBox(ctx, raw, true);
  }

  function handlePasteBoxSubmit(ctx, ev) {
    ev.preventDefault();
    if (ctx.state.openModal !== ctx.els.modalPaste) return;
    const text = ctx.els.pasteInput.value;
    if (!text) {
      syncPasteSubmit(ctx);
      return;
    }
    sendTextFromPasteBox(ctx, text, false);
  }

  function wirePasteBoxEvents(ctx) {
    const { els, actions } = ctx;
    els.pasteClose.addEventListener('click', () => actions.setModalState(els.modalPaste, false));
    els.pasteCancel.addEventListener('click', () => actions.setModalState(els.modalPaste, false));
    els.pasteInput.addEventListener('input', () => {
      actions.setErr(els.pasteError, '');
      syncPasteSubmit(ctx);
    });
    els.pasteInput.addEventListener('paste', (ev) => handlePasteBoxPaste(ctx, ev));
    els.formPaste.addEventListener('submit', (ev) => handlePasteBoxSubmit(ctx, ev));
  }

  window.DASH_TERM_PASTEBOX = Object.freeze({
    NO_CLIPBOARD_REASON,
    collectPasteBoxEls,
    openPasteBox,
    clearPasteBox,
    wirePasteBoxEvents,
  });
})();

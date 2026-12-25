// SPDX-License-Identifier: Apache-2.0
// File selection and sequential uploads for /terminal.
(() => {
  'use strict';

  const MAX_UPLOAD_BYTES = 25 * 1024 * 1024;
  const MAX_UPLOAD_FILES = 20;
  const SAFE_PATH_RE = /^[A-Za-z0-9/._+-]+$/;

  function formatUploadPaths(paths) {
    if (!paths.length) return '';
    return paths.map(path => {
      if (typeof path !== 'string' || !path.startsWith('/') || /[\p{Cc}\u2028\u2029]/u.test(path)) {
        throw new Error('The server returned an invalid file path.');
      }
      return SAFE_PATH_RE.test(path) ? path : "'" + path.replaceAll("'", "'\\''") + "'";
    }).join(' ') + ' ';
  }

  function supportedSession(session) {
    return Boolean(session && !(session.kind === 'foreman' && session.cli && session.cli !== 'claude'));
  }

  function collectUploadEls(byId) {
    return {
      btnUpload: byId('btn-upload'),
      touchUpload: byId('touch-bar').querySelector('[data-touch-key="Upload"]'),
      uploadInput: byId('term-upload-input'),
      uploadBar: byId('term-upload-bar'),
      uploadText: byId('term-upload-text'),
      uploadInsert: byId('btn-upload-insert'),
      uploadAction: byId('btn-upload-action'),
    };
  }

  function ready(ctx) {
    const { state, ui } = ctx;
    const term = window.DASH_TERM_UI;
    const entry = term.activeEntryOf(state);
    return state.unlocked && !state.unloading && !document.hidden && !ui.searchOpen &&
      !term.isInputBlocked(ctx) && supportedSession(term.activeSessionOf(state)) &&
      term.isEntryConnected(entry) && !entry.disposed && Boolean(entry.adapter);
  }

  function ownsUpload({ state, ui }, { targetId, entry, seq }) {
    return ui.upload?.seq === seq && state.activeId === targetId && state.tabs.get(targetId) === entry &&
      !entry.disposed && state.unlocked && !state.unloading;
  }

  function canPaste(ctx, batch) {
    return ready(ctx) && batch.entry.ws === batch.ws && batch.entry.adapter === batch.adapter && !batch.interrupted;
  }

  function resetUpload(ctx) {
    const batch = ctx.ui.upload;
    ctx.ui.upload = null;
    if (batch) batch.controller.abort();
    ctx.els.uploadBar.hidden = true;
    ctx.els.uploadInsert.hidden = true;
    ctx.els.uploadText.textContent = '';
  }

  function syncUpload(ctx) {
    const { els, ui, state } = ctx;
    const batch = ui.upload;
    if (!state.unlocked || state.unloading) {
      // A revoked grant locks the page without disposing the tabs.
      for (const entry of state.tabs.values()) entry.pendingUpload = null;
      resetUpload(ctx);
    } else if (batch && !ownsUpload(ctx, batch)) resetUpload(ctx);
    // Let the current POST return its path, but never resume automatic input after an interruption.
    else if (batch?.busy && !canPaste(ctx, batch)) batch.interrupted = true;
    const pending = window.DASH_TERM_UI.activeEntryOf(state)?.pendingUpload;
    if (pending && ready(ctx)) show(ctx, 'warn', pending.text, true);
    else if (!els.uploadInsert.hidden) resetUpload(ctx);
    const session = window.DASH_TERM_UI.activeSessionOf(state);
    const disabled = Boolean(ui.upload?.busy || pending) || !ready(ctx);
    for (const button of [els.btnUpload, els.touchUpload]) {
      button.disabled = disabled;
      button.title = session && !supportedSession(session) ? 'This Foreman cannot read uploaded files.' : 'Upload files';
    }
  }

  function show(ctx, kind, text, insert = false) {
    const { uploadBar, uploadText, uploadAction, uploadInsert } = ctx.els;
    uploadInsert.hidden = !insert;
    uploadBar.className = 'tbanner ' + kind;
    uploadText.textContent = text;
    uploadAction.textContent = kind === 'info' ? 'Cancel' : 'Dismiss';
    uploadBar.hidden = false;
  }

  function openFilePicker(ctx) {
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (!ready(ctx) || ctx.ui.upload?.busy || entry.pendingUpload) return;
    ctx.ui.uploadSeq = (ctx.ui.uploadSeq || 0) + 1;
    ctx.ui.upload = {
      seq: ctx.ui.uploadSeq,
      targetId: ctx.state.activeId, entry, ws: entry.ws, adapter: entry.adapter,
      controller: new window.AbortController(), busy: false,
    };
    ctx.els.uploadInput.click();
  }

  function finishUpload(ctx, batch, paths, warnings, stopped) {
    let success = '';
    const paste = canPaste(ctx, batch);
    if (stopped || !paste) warnings.push('Upload stopped.');
    else if (paths.length) {
      if (batch.adapter.paste(paths.join(''))) {
        success = 'Uploaded ' + paths.length + (paths.length === 1 ? ' file. Path pasted.' : ' files. Paths pasted.');
      } else warnings.push('Could not paste the uploaded paths.');
    }
    if (paths.length && !success) warnings.push('Uploaded but not pasted: ' + paths.join(''));
    const text = [success, ...warnings].join(' ').trim();
    if (!stopped && paths.length && !success) {
      batch.entry.pendingUpload = { text, paths: paths.join('') };
      ctx.els.uploadBar.hidden = true;
    } else show(ctx, warnings.length ? 'warn' : 'ok', text);
  }

  async function uploadFiles(ctx, batch, files) {
    if (files.length > MAX_UPLOAD_FILES) {
      show(ctx, 'warn', 'Select up to ' + MAX_UPLOAD_FILES + ' files at a time.');
      ctx.ui.upload = null;
      return;
    }
    batch.busy = true;
    syncUpload(ctx);
    const paths = [];
    const warnings = [];
    try {
      for (const [index, file] of files.entries()) {
        if (!file.size || file.size > MAX_UPLOAD_BYTES) {
          warnings.push(file.name + (file.size ? ' exceeds 25 MiB.' : ' is empty.'));
          continue;
        }
        show(ctx, 'info', 'Uploading ' + (index + 1) + ' of ' + files.length + ': ' + file.name + '…');
        try {
          const data = await ctx.actions.fetchJson('/api/terms/' + encodeURIComponent(batch.targetId) + '/upload', {
            method: 'POST',
            headers: { 'Content-Type': 'application/octet-stream', 'X-File-Name': encodeURIComponent(file.name) },
            body: file,
            signal: batch.controller.signal,
          });
          if (!ownsUpload(ctx, batch)) return;
          paths.push(formatUploadPaths([data?.path]));
        } catch (err) {
          if (!ownsUpload(ctx, batch)) return;
          warnings.push(file.name + ': ' + err.message);
          if ([401, 403, 404, 409].includes(err.status)) {
            return finishUpload(ctx, batch, paths, warnings, true);
          }
        }
        if (!canPaste(ctx, batch)) break;
      }
      finishUpload(ctx, batch, paths, warnings);
    } finally {
      if (ctx.ui.upload?.seq === batch.seq) {
        ctx.ui.upload = null;
        syncUpload(ctx);
      }
    }
  }

  function wireUploadEvents(ctx) {
    const { btnUpload, uploadAction, uploadInput, uploadInsert } = ctx.els;
    btnUpload.addEventListener('click', () => openFilePicker(ctx));
    uploadInput.addEventListener('cancel', () => {
      if (!ctx.ui.upload?.busy) ctx.ui.upload = null;
    });
    uploadInput.addEventListener('change', () => {
      const files = Array.from(uploadInput.files);
      uploadInput.value = '';
      const batch = ctx.ui.upload;
      if (!files.length || batch?.busy || !ctx.state.unlocked || ctx.state.unloading) return;
      if (!batch || !ownsUpload(ctx, batch) || !canPaste(ctx, batch)) {
        resetUpload(ctx);
        show(ctx, 'warn', 'The terminal changed or is unavailable. Select Upload again when connected.');
        return;
      }
      uploadFiles(ctx, batch, files);
    });
    uploadInsert.addEventListener('click', () => {
      const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
      if (uploadInsert.hidden || !entry?.pendingUpload || !ready(ctx)) return;
      if (!entry.adapter.paste(entry.pendingUpload.paths)) {
        entry.pendingUpload.text = 'Could not paste the uploaded paths. ' + entry.pendingUpload.paths;
      } else {
        entry.pendingUpload = null;
        show(ctx, 'ok', 'Paths pasted.');
      }
      syncUpload(ctx);
    });
    uploadAction.addEventListener('click', () => {
      const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
      if (entry) entry.pendingUpload = null;
      resetUpload(ctx);
      syncUpload(ctx);
    });
    document.addEventListener('visibilitychange', () => syncUpload(ctx));
  }

  window.DASH_TERM_UPLOAD = Object.freeze({
    MAX_UPLOAD_BYTES, MAX_UPLOAD_FILES, SAFE_PATH_RE, formatUploadPaths, supportedSession, ownsUpload,
    collectUploadEls, syncUpload, resetUpload, openFilePicker, wireUploadEvents,
  });
})();

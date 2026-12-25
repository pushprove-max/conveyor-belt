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

  function sameTarget(ctx, batch) {
    const { state, ui } = ctx;
    const { targetId, entry, ws, adapter } = batch;
    return ui.upload === batch && state.activeId === targetId && state.tabs.get(targetId) === entry &&
      !entry.disposed && state.unlocked && !state.unloading && entry.ws === ws &&
      entry.adapter === adapter && window.DASH_TERM_UI.isEntryConnected(entry);
  }

  function resetUpload(ctx) {
    const batch = ctx.ui.upload;
    ctx.ui.upload = null;
    if (batch) batch.controller.abort();
    ctx.els.uploadBar.hidden = true;
    ctx.els.uploadText.textContent = '';
  }

  function syncUpload(ctx) {
    const { els, ui, state } = ctx;
    if (!state.unlocked || (ui.upload && !sameTarget(ctx, ui.upload))) resetUpload(ctx);
    const session = window.DASH_TERM_UI.activeSessionOf(state);
    const disabled = Boolean(ui.upload?.busy) || !ready(ctx);
    for (const button of [els.btnUpload, els.touchUpload]) {
      button.disabled = disabled;
      button.title = session && !supportedSession(session) ? 'This Foreman cannot read uploaded files.' : 'Upload files';
    }
  }

  function show(ctx, kind, text) {
    const { uploadBar, uploadText, uploadAction } = ctx.els;
    uploadBar.className = 'tbanner ' + kind;
    uploadText.textContent = text;
    uploadAction.textContent = kind === 'info' ? 'Cancel' : 'Dismiss';
    uploadBar.hidden = false;
  }

  function openFilePicker(ctx) {
    if (!ready(ctx) || ctx.ui.upload?.busy) return;
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    // The batch object itself is the generation token, even for two picks on the same socket.
    ctx.ui.upload = {
      targetId: ctx.state.activeId, entry, ws: entry.ws, adapter: entry.adapter,
      controller: new window.AbortController(), busy: false,
    };
    ctx.els.uploadInput.click();
  }

  function finishUpload(ctx, paths, warnings, stopped) {
    let success = '';
    if (stopped) warnings.push('Upload stopped.');
    else if (!ready(ctx)) warnings.push('Upload stopped. The terminal is not ready for input.');
    else if (paths.length) {
      if (ctx.ui.upload.adapter.paste(paths.join(''))) {
        success = 'Uploaded ' + paths.length + (paths.length === 1 ? ' file. Path pasted.' : ' files. Paths pasted.');
      } else warnings.push('Could not paste the uploaded paths.');
    }
    if (paths.length && !success) warnings.push('Uploaded but not pasted: ' + paths.join(''));
    show(ctx, warnings.length ? 'warn' : 'ok', [success, ...warnings].join(' ').trim());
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
          if (!sameTarget(ctx, batch)) return;
          paths.push(formatUploadPaths([data?.path]));
        } catch (err) {
          if (!sameTarget(ctx, batch)) return;
          warnings.push(file.name + ': ' + err.message);
          if ([401, 403, 404, 409].includes(err.status)) {
            return finishUpload(ctx, paths, warnings, true);
          }
        }
        if (!ready(ctx)) break;
      }
      finishUpload(ctx, paths, warnings);
    } finally {
      if (ctx.ui.upload === batch) {
        if (sameTarget(ctx, batch)) ctx.ui.upload = null;
        syncUpload(ctx);
      }
    }
  }

  function wireUploadEvents(ctx) {
    const { btnUpload, uploadAction, uploadInput } = ctx.els;
    btnUpload.addEventListener('click', () => openFilePicker(ctx));
    uploadInput.addEventListener('cancel', () => {
      if (!ctx.ui.upload?.busy) ctx.ui.upload = null;
    });
    uploadInput.addEventListener('change', () => {
      const files = Array.from(uploadInput.files);
      uploadInput.value = '';
      const batch = ctx.ui.upload;
      if (!files.length || batch?.busy || !ctx.state.unlocked || ctx.state.unloading) return;
      if (!batch || !sameTarget(ctx, batch) || !ready(ctx)) {
        resetUpload(ctx);
        show(ctx, 'warn', 'The terminal changed or is unavailable. Select Upload again when connected.');
        return;
      }
      uploadFiles(ctx, batch, files);
    });
    uploadAction.addEventListener('click', () => {
      resetUpload(ctx);
      syncUpload(ctx);
    });
    document.addEventListener('visibilitychange', () => syncUpload(ctx));
  }

  window.DASH_TERM_UPLOAD = Object.freeze({
    MAX_UPLOAD_BYTES, MAX_UPLOAD_FILES, SAFE_PATH_RE, formatUploadPaths, supportedSession,
    collectUploadEls, syncUpload, resetUpload, openFilePicker, wireUploadEvents,
  });
})();

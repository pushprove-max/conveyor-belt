// SPDX-License-Identifier: Apache-2.0
// File selection and sequential uploads for /terminal.
(() => {
  'use strict';

  const MAX_UPLOAD_BYTES = 25 * 1024 * 1024;
  const MAX_UPLOAD_FILES = 20;
  const FOREMAN_NOTICE = 'This Foreman cannot read uploaded files.';
  const SAFE_PATH_RE = /^[A-Za-z0-9/._+-]+$/;

  function validateUploadPath(path) {
    if (typeof path !== 'string' || !path.startsWith('/') || /[\p{Cc}\u2028\u2029]/u.test(path)) {
      throw new Error('The server returned an invalid file path.');
    }
    return path;
  }

  function formatUploadPaths(paths) {
    if (!paths.length) return '';
    return paths.map(path => {
      validateUploadPath(path);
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
      dropOverlay: byId('term-drop-ov'),
      uploadBar: byId('term-upload-bar'),
      uploadText: byId('term-upload-text'),
      uploadInsert: byId('btn-upload-insert'),
      uploadAction: byId('btn-upload-action'),
    };
  }

  function available(ctx, entry) {
    const { state, ui } = ctx;
    const term = window.DASH_TERM_UI;
    return state.unlocked && !state.unloading && !document.hidden && !ui.searchOpen &&
      !term.isInputBlocked(ctx) &&
      term.isEntryConnected(entry) && !entry.disposed && Boolean(entry.adapter);
  }

  function ready(ctx) {
    const term = window.DASH_TERM_UI;
    return available(ctx, term.activeEntryOf(ctx.state)) && supportedSession(term.activeSessionOf(ctx.state));
  }

  function ownsUpload({ state, ui }, { targetId, entry, seq }) {
    return ui.upload?.seq === seq && state.activeId === targetId && state.tabs.get(targetId) === entry &&
      !entry.disposed && state.unlocked && !state.unloading;
  }

  function canPaste(ctx, batch) {
    return ready(ctx) && batch.entry.ws === batch.ws && batch.entry.adapter === batch.adapter && !batch.interrupted;
  }

  function resetUpload(ctx) {
    ctx.els.dropOverlay.hidden = true;
    const batch = ctx.ui.upload;
    ctx.ui.upload = null;
    if (batch) batch.controller.abort();
    ctx.els.uploadBar.hidden = true;
    ctx.els.uploadInsert.hidden = true;
    ctx.els.uploadText.textContent = '';
  }

  function syncDropOverlay(ctx) {
    const overlay = ctx.els.dropOverlay;
    if (overlay.hidden) return;
    const target = ctx.state.tabs.get(overlay.dataset.sessionId);
    if (ctx.ui.upload?.busy || !available(ctx, target) || target.pane.hidden) overlay.hidden = true;
  }

  function interruptUpload(ctx, batch) {
    // Let the current POST return its path, but never resume automatic input after an interruption.
    batch.interrupted = true;
    const { entry } = batch;
    const term = window.DASH_TERM_UI;
    if (!batch.current || term.isEntryConnected(entry)) return;
    const info = term.effectiveBannerInfo(ctx.state, term.activeSessionOf(ctx.state), entry);
    let reason = 'Connection lost.';
    if (info?.kind === 'disconnected') reason = 'Disconnected.';
    else if (info?.kind === 'exited') reason = term.exitedBannerText(info.exitStatus);
    else if (info?.kind === 'ended') reason = 'Session ended.';
    const saved = batch.paths.length ? ' Saved: ' + batch.paths.join('') : '';
    show(ctx, 'info', reason + ' Upload stops after ' + batch.current + '.' + saved);
  }

  function syncUpload(ctx) {
    const { els, ui, state } = ctx;
    const batch = ui.upload;
    syncDropOverlay(ctx);
    if (!state.unlocked || state.unloading) {
      // A revoked grant locks the page without disposing the tabs.
      for (const entry of state.tabs.values()) entry.pendingUpload = null;
      resetUpload(ctx);
    } else if (batch && !ownsUpload(ctx, batch)) resetUpload(ctx);
    else if (batch?.busy && !canPaste(ctx, batch)) interruptUpload(ctx, batch);
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    const pending = entry?.pendingUpload;
    const canInsert = ready(ctx);
    els.uploadInsert.disabled = !canInsert;
    if (pending && (canInsert || !window.DASH_TERM_UI.isEntryConnected(entry))) show(ctx, 'warn', pending.text, true);
    else if (!els.uploadInsert.hidden) resetUpload(ctx);
    const session = window.DASH_TERM_UI.activeSessionOf(state);
    const chatMode = Boolean(entry && entry.viewMode === 'chat' && typeof ctx.actions.openChatAttach === 'function');
    const chatCanAttach = Boolean(chatMode && state.unlocked && !state.unloading && session && !session.dead &&
      !ui.searchOpen && !window.DASH_TERM_UI.isInputBlocked(ctx));
    const disabled = Boolean(ui.upload?.busy || pending) || !canInsert;
    els.btnUpload.disabled = chatMode ? !chatCanAttach : disabled;
    els.btnUpload.title = chatMode ? 'Attach files' : (session && !supportedSession(session) ? FOREMAN_NOTICE : 'Upload files');
    els.touchUpload.disabled = disabled;
    els.touchUpload.title = session && !supportedSession(session) ? FOREMAN_NOTICE : 'Upload files';
  }

  function show(ctx, kind, text, insert = false) {
    const { uploadBar, uploadText, uploadAction, uploadInsert } = ctx.els;
    uploadInsert.hidden = !insert;
    uploadBar.className = 'tbanner ' + kind;
    uploadText.textContent = text;
    uploadAction.textContent = kind === 'info' ? 'Cancel' : 'Dismiss';
    uploadBar.hidden = false;
  }

  function beginUpload(ctx) {
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (ctx.ui.upload?.busy || entry?.pendingUpload || !ready(ctx)) {
      const reason = ctx.ui.upload?.busy ? 'Wait for the current upload to finish.'
        : ctx.ui.searchOpen ? 'Close Find first.'
        : entry?.pendingUpload ? 'Select Insert path or Dismiss first.'
        : 'The terminal is unavailable.';
      ctx.actions.showNotice('Cannot upload files. ' + reason, ctx.state.activeId, true);
      return;
    }
    ctx.ui.uploadSeq = (ctx.ui.uploadSeq || 0) + 1;
    ctx.ui.upload = {
      seq: ctx.ui.uploadSeq,
      targetId: ctx.state.activeId, entry, ws: entry.ws, adapter: entry.adapter,
      controller: new window.AbortController(), busy: false,
    };
    return ctx.ui.upload;
  }

  function openFilePicker(ctx) {
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (entry && entry.viewMode === 'chat' && typeof ctx.actions.openChatAttach === 'function') {
      ctx.actions.openChatAttach(entry.id);
      return;
    }
    if (beginUpload(ctx)) ctx.els.uploadInput.click();
  }

  function finishBatch(ctx, batch, rawPaths, warnings, stopped) {
    if (batch.mode === 'stage') {
      if (typeof batch.onStage === 'function') batch.onStage(rawPaths, warnings, stopped);
      return;
    }
    let success = '';
    const paste = canPaste(ctx, batch);
    const paths = rawPaths.map(path => formatUploadPaths([path]));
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

  async function stageChatFiles(targetId, files, opts = {}) {
    const { signal, fetchJson, isAlive, onProgress, onStage } = opts;
    if (!files.length) return;
    if (files.length > MAX_UPLOAD_FILES) {
      if (typeof onStage === 'function') onStage([], ['Select up to ' + MAX_UPLOAD_FILES + ' files at a time.'], false);
      return;
    }
    const items = [];
    const warnings = [];
    let stopped = false;
    for (const [index, file] of files.entries()) {
      if (!file.size || file.size > MAX_UPLOAD_BYTES) {
        warnings.push(file.name + (file.size ? ' exceeds 25 MiB.' : ' is empty.'));
        continue;
      }
      if (typeof onProgress === 'function') {
        onProgress('Uploading ' + (index + 1) + ' of ' + files.length + ': ' + file.name + '…');
      }
      try {
        const data = await fetchJson('/api/terms/' + encodeURIComponent(targetId) + '/upload', {
          method: 'POST',
          headers: { 'Content-Type': 'application/octet-stream', 'X-File-Name': encodeURIComponent(file.name) },
          body: file,
          signal,
        });
        if (typeof isAlive === 'function' && !isAlive()) return;
        items.push({
          path: validateUploadPath(data?.path),
          name: file.name,
          type: file.type || '',
          size: file.size || 0,
        });
      } catch (err) {
        if (typeof isAlive === 'function' && !isAlive()) return;
        warnings.push(file.name + ': ' + err.message);
        stopped = [401, 403, 404, 409].includes(err.status);
      }
      if (stopped || (typeof isAlive === 'function' && !isAlive())) {
        const remaining = files.slice(index + 1);
        if (remaining.length) warnings.push('Not sent: ' + remaining.map(item => item.name).join(', '));
        break;
      }
    }
    finishBatch(null, { mode: 'stage', onStage }, items, warnings, stopped);
  }

  async function uploadFiles(ctx, files, batch = beginUpload(ctx)) {
    if (!batch) return;
    if (files.length > MAX_UPLOAD_FILES) {
      show(ctx, 'warn', 'Select up to ' + MAX_UPLOAD_FILES + ' files at a time.');
      ctx.ui.upload = null;
      return;
    }
    const rawPaths = [];
    const paths = [];
    batch.paths = paths;
    batch.busy = true;
    syncUpload(ctx);
    const warnings = [];
    let stopped = false;
    try {
      for (const [index, file] of files.entries()) {
        if (!file.size || file.size > MAX_UPLOAD_BYTES) {
          warnings.push(file.name + (file.size ? ' exceeds 25 MiB.' : ' is empty.'));
          continue;
        }
        batch.current = file.name;
        show(ctx, 'info', 'Uploading ' + (index + 1) + ' of ' + files.length + ': ' + file.name + '…');
        try {
          const data = await ctx.actions.fetchJson('/api/terms/' + encodeURIComponent(batch.targetId) + '/upload', {
            method: 'POST',
            headers: { 'Content-Type': 'application/octet-stream', 'X-File-Name': encodeURIComponent(file.name) },
            body: file,
            signal: batch.controller.signal,
          });
          if (!ownsUpload(ctx, batch)) return;
          const raw = validateUploadPath(data?.path);
          rawPaths.push(raw);
          paths.push(formatUploadPaths([raw]));
        } catch (err) {
          if (!ownsUpload(ctx, batch)) return;
          warnings.push(file.name + ': ' + err.message);
          stopped = [401, 403, 404, 409].includes(err.status);
        }
        if (stopped || !canPaste(ctx, batch)) {
          const remaining = files.slice(index + 1);
          if (remaining.length) warnings.push('Not sent: ' + remaining.map(item => item.name).join(', '));
          break;
        }
      }
      finishBatch(ctx, batch, rawPaths, warnings, stopped);
    } finally {
      if (ctx.ui.upload?.seq === batch.seq) {
        ctx.ui.upload = null;
        syncUpload(ctx);
      }
    }
  }

  function dropTarget(ctx, target) {
    const { els, state, ui } = ctx;
    if (!els.panes.contains(target) || ui.upload?.busy) return;
    const pane = target.closest('.pane[data-session-id]');
    if (!pane && (state.splitIds || target !== els.panes)) return;
    const id = pane ? pane.dataset.sessionId : state.activeId;
    const entry = state.tabs.get(id);
    const session = state.sessions.find(s => s.id === id);
    if (!entry || entry.pane.hidden || entry.disposed || (pane && pane !== entry.pane)) return;
    if (entry.viewMode === 'chat' && typeof ctx.actions.stageChatFiles === 'function') {
      const term = window.DASH_TERM_UI;
      if (!state.unlocked || state.unloading || document.hidden || ui.searchOpen || term.isInputBlocked(ctx) || !session || session.dead) return;
      return session;
    }
    if (!available(ctx, entry) || entry.pendingUpload) return;
    return session;
  }

  function wireDropEvents(ctx) {
    const { els, state, actions } = ctx;
    const overlay = els.dropOverlay;
    const clear = () => { overlay.hidden = true; };
    function refuse(id, message) {
      if (id === state.activeId) show(ctx, 'warn', message);
      else actions.showNotice(message, null, true);
    }
    function handle(ev) {
      clear();
      const data = ev.dataTransfer;
      if (!data || !(Array.from(data.types || []).includes('Files') || data.files?.length ||
          Array.from(data.items || []).some(item => item.kind === 'file'))) return;
      ev.preventDefault();
      const session = dropTarget(ctx, ev.target);
      if (!session) return;
      const { id } = session;
      const entry = state.tabs.get(id);
      const chatDrop = Boolean(entry && entry.viewMode === 'chat' && typeof actions.stageChatFiles === 'function');
      if (!chatDrop && !supportedSession(session)) {
        if (ev.type === 'drop') refuse(id, FOREMAN_NOTICE);
        return;
      }
      if (ev.type === 'dragover') {
        overlay.dataset.sessionId = id;
        overlay.textContent = (chatDrop ? 'Drop files to attach to ' : 'Drop files into ') +
          window.DASH_TERM_UI.sessionNameWithSubtitle(session) +
          ' · ' + (session.host || window.DASH_TERM_CHROME.railSectionTag([session]));
        overlay.hidden = false;
        return;
      }
      if (Array.from(data.items || []).some(item => item.webkitGetAsEntry?.()?.isDirectory)) {
        refuse(id, 'Select files only. You cannot upload folders.');
        return;
      }
      const files = Array.from(data.files);
      if (!files.length) return;
      if (state.splitIds) actions.focusSplitPane(id);
      if (chatDrop) {
        actions.stageChatFiles(id, files);
        return;
      }
      if (state.activeId === id && state.tabs.get(id) === entry) uploadFiles(ctx, files);
    }
    document.addEventListener('dragover', handle, true);
    document.addEventListener('drop', handle, true);
    document.addEventListener('dragend', clear, true);
    document.addEventListener('dragleave', ev => {
      if (!ev.relatedTarget || !els.panes.contains(ev.relatedTarget)) clear();
    });
    window.addEventListener('blur', clear);
  }

  function wireUploadEvents(ctx) {
    wireDropEvents(ctx);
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
      uploadFiles(ctx, files, batch);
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
      if (entry && !uploadInsert.hidden) entry.pendingUpload = null;
      resetUpload(ctx);
      syncUpload(ctx);
    });
    document.addEventListener('visibilitychange', () => syncUpload(ctx));
  }

  window.DASH_TERM_UPLOAD = Object.freeze({
    MAX_UPLOAD_BYTES, MAX_UPLOAD_FILES, SAFE_PATH_RE, FOREMAN_NOTICE, validateUploadPath, formatUploadPaths, supportedSession, ownsUpload,
    collectUploadEls, syncUpload, resetUpload, openFilePicker, finishBatch, stageChatFiles, uploadFiles, wireUploadEvents,
  });
})();

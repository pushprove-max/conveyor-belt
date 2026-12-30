// SPDX-License-Identifier: Apache-2.0
// Pure rules and per-pane multiline composer, staged attachment pills, Stop/Queue controls,
// and single-flight queued follow-up controller for the /terminal Chat overlay.
(() => {
  'use strict';

  const PANE_ID_RE = /^%[0-9]+$/;
  const MAX_INPUT_LINES = 8;
  const MAX_INPUT_VIEWPORT_RATIO = 0.4;
  const DESKTOP_FONT_PX = 12.5;
  const COARSE_FONT_PX = 16;
  const INPUT_LINE_HEIGHT_RATIO = 1.4;

  function isCoarsePointerNow() {
    return Boolean(window.DASH_TERM_UI && typeof window.DASH_TERM_UI.isCoarsePointer === 'function'
      && window.DASH_TERM_UI.isCoarsePointer(window));
  }

  function composerKeyAction(ev, opts) {
    if (!ev || ev.type !== 'keydown') return 'ignore';
    if (ev.isComposing || ev.keyCode === 229) return 'ignore';
    if (ev.key !== 'Enter') return 'ignore';
    if ((ev.ctrlKey || ev.metaKey) && !ev.shiftKey && !ev.altKey) return 'submit';
    if (opts && opts.coarse) return 'ignore';
    if (!ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey) return 'submit';
    return 'ignore';
  }

  function readInputMetrics(input, coarse) {
    const cs = typeof window.getComputedStyle === 'function' ? window.getComputedStyle(input) : null;
    const rawLhStr = cs ? String(cs.lineHeight || '').trim() : '';
    const rawLh = /px$/i.test(rawLhStr) ? parseFloat(rawLhStr) : NaN;
    const rawFsStr = cs ? String(cs.fontSize || '').trim() : '';
    const rawFs = /px$/i.test(rawFsStr) ? parseFloat(rawFsStr) : NaN;
    const scale = window.DASH_TERM_DISPLAY.chatFontScale(window.CT_TERM_PREFS.readPrefs(window), window.innerWidth);
    const fallbackFs = coarse ? Math.max(COARSE_FONT_PX, DESKTOP_FONT_PX * scale) : DESKTOP_FONT_PX * scale;
    const lineHeight = Number.isFinite(rawLh) && rawLh > 0
      ? rawLh
      : (Number.isFinite(rawFs) && rawFs > 0 ? rawFs : fallbackFs) * INPUT_LINE_HEIGHT_RATIO;
    const pt = cs ? (parseFloat(cs.paddingTop) || 0) : 0;
    const pb = cs ? (parseFloat(cs.paddingBottom) || 0) : 0;
    const bt = cs ? (parseFloat(cs.borderTopWidth) || 0) : 0;
    const bb = cs ? (parseFloat(cs.borderBottomWidth) || 0) : 0;
    const isBorderBox = cs ? cs.boxSizing !== 'content-box' : true;
    const border = isBorderBox ? (bt + bb) : 0;
    const extras = isBorderBox ? (pt + pb + bt + bb) : 0;
    const vv = window.visualViewport;
    const vvH = vv ? Number(vv.height) : NaN;
    const winH = Number(window.innerHeight);
    const visH = (Number.isFinite(vvH) && vvH > 0) ? vvH : ((Number.isFinite(winH) && winH > 0) ? winH : 0);
    return { lineHeight, border, extras, visH };
  }

  function computeInputHeight({ value, rows, scrollHeight, lineHeight, border, extras, viewportHeight }) {
    if (!value) return { height: '', overflowY: 'hidden' };
    const scrollH = Number(scrollHeight) || 0;
    if (scrollH <= 0) return null;
    const baseH = Math.ceil((Number(rows) || 1) * lineHeight + extras);
    const lineCap = Math.ceil(MAX_INPUT_LINES * lineHeight + extras);
    const vpCap = viewportHeight > 0 ? Math.floor(viewportHeight * MAX_INPUT_VIEWPORT_RATIO) : lineCap;
    const minLine = Math.ceil(lineHeight + extras);
    const maxHeight = Math.max(minLine, Math.min(lineCap, vpCap));
    const needed = scrollH + border;
    if (needed > maxHeight) return { height: `${Math.round(maxHeight)}px`, overflowY: 'auto' };
    if (needed > baseH) return { height: `${Math.round(needed)}px`, overflowY: 'hidden' };
    return { height: '', overflowY: 'hidden' };
  }

  function isWorkingState(agentState) {
    return agentState === 'working';
  }

  function isSettledState(agentState) {
    return agentState === 'idle' || agentState === 'done';
  }

  function canSubmitDraft({ text, attachments, uploading }) {
    if (uploading) return false;
    const hasText = typeof text === 'string' && text.trim().length > 0;
    const hasAtts = Array.isArray(attachments) && attachments.length > 0;
    return hasText || hasAtts;
  }

  function buildSendBody({ text, attachments, paneId }) {
    const cleanText = typeof text === 'string' ? text : '';
    const paths = Array.isArray(attachments)
      ? attachments.map((a) => (typeof a === 'string' ? a : a && a.path)).filter((p) => typeof p === 'string' && p)
      : [];
    const body = { text: cleanText, attachments: paths };
    if (typeof paneId === 'string' && PANE_ID_RE.test(paneId)) body.paneId = paneId;
    return body;
  }

  function baseName(p) {
    const parts = String(p || '').split('/');
    return parts[parts.length - 1] || String(p || '');
  }

  function normalizeClipboardFiles(clipboardData) {
    if (!clipboardData) return [];
    const raw = clipboardData.files && clipboardData.files.length
      ? Array.from(clipboardData.files)
      : Array.from(clipboardData.items || [], (item) => (item && typeof item.getAsFile === 'function' ? item.getAsFile() : null)).filter(Boolean);
    const normMime = window.DASH_TERM_PASTE && typeof window.DASH_TERM_PASTE.normalizeImageType === 'function'
      ? window.DASH_TERM_PASTE.normalizeImageType
      : () => '';
    return raw.map((file) => {
      if (file && file.name) return file;
      const mime = normMime(file && file.type);
      const ext = mime ? mime.split('/')[1].replace('jpeg', 'jpg') : 'bin';
      return new window.File([file], `clipboard.${ext}`, { type: (file && file.type) || 'application/octet-stream' });
    });
  }

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function applyChatInputAttrs(el) {
    el.setAttribute('autocomplete', 'off');
    el.setAttribute('data-1p-ignore', 'true');
    el.setAttribute('data-lpignore', 'true');
    el.setAttribute('data-bwignore', 'true');
    el.setAttribute('data-form-type', 'other');
  }

  function createComposerState() {
    return {
      draftText: '',
      attachments: [],
      uploading: false,
      uploadSeq: 0,
      uploadAbort: null,
      sending: false,
      sendingQueued: false,
      stopping: false,
      queued: null,
      wasWorking: false,
      error: '',
      status: '',
      paneId: null,
      dom: null,
    };
  }

  function queueSummaryText(item) {
    const parts = [];
    const trimmed = typeof item.text === 'string' ? item.text.trim().replace(/\s+/g, ' ') : '';
    if (trimmed) parts.push(trimmed);
    const count = Array.isArray(item.attachments) ? item.attachments.length : 0;
    if (count > 0) parts.push(`[${count} attachment${count === 1 ? '' : 's'}]`);
    return parts.join(' ');
  }

  function createTermChatComposer(deps) {
    const { state, actions, sessionOf, isChatOpen, agentStateOf, openLightbox, onAfterSend, onBeforeSend, onInputResize } = deps;

    function syncInputHeight(entry, dom) {
      const targetDom = dom || (entry && entry.chat && entry.chat.composer && entry.chat.composer.dom);
      if (!targetDom || !targetDom.input) return;
      const input = targetDom.input;
      const prevH = input.style.height;
      const prevOv = input.style.overflowY;
      let next;
      if (!input.value) {
        next = { height: '', overflowY: 'hidden' };
      } else {
        const { lineHeight, border, extras, visH } = readInputMetrics(input, isCoarsePointerNow());
        input.style.height = '';
        next = computeInputHeight({
          value: input.value,
          rows: input.rows,
          scrollHeight: input.scrollHeight,
          lineHeight,
          border,
          extras,
          viewportHeight: visH,
        });
        if (!next) {
          input.style.height = prevH;
          input.style.overflowY = 'hidden';
          return;
        }
      }
      input.style.height = next.height;
      input.style.overflowY = next.overflowY;
      if ((prevH !== next.height || prevOv !== next.overflowY) && typeof onInputResize === 'function') {
        onInputResize(entry);
      }
    }

    function isSessionWritable(entry) {
      const session = sessionOf(entry.id);
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      if (!session || session.dead || !state.unlocked || state.unloading) return false;
      if (entry.status === 'ended') return false;
      return true;
    }

    function ensureDom(entry) {
      const chat = entry && entry.chat;
      if (!chat) return null;
      const c = chat.composer;
      if (c.dom) return c.dom;

      const queueEl = h(document, 'div', 'chat-queue');
      queueEl.hidden = true;
      queueEl.setAttribute('aria-label', 'Queued follow-up');

      const comp = h(document, 'div', 'chat-comp');
      const errEl = h(document, 'div', 'tbanner bad chat-comp-err');
      errEl.setAttribute('role', 'alert');
      errEl.hidden = true;
      const statusEl = h(document, 'div', 'chat-comp-status');
      statusEl.setAttribute('role', 'status');
      statusEl.hidden = true;

      const cbox = h(document, 'div', 'chat-cbox');
      const pillsEl = h(document, 'div', 'chat-pills');
      pillsEl.hidden = true;

      const input = h(document, 'textarea', 'chat-input');
      input.rows = state.phoneLayout ? 1 : 2;
      input.setAttribute('aria-label', 'Chat message');
      applyChatInputAttrs(input);

      const fileInput = h(document, 'input', 'chat-attach-input');
      fileInput.type = 'file';
      fileInput.multiple = true;
      fileInput.hidden = true;

      const cbar = h(document, 'div', 'chat-cbar');
      const attachBtn = h(document, 'button', 'tbtn chat-attach-btn', '+ Attach');
      attachBtn.type = 'button';

      const cacts = h(document, 'span', 'chat-cacts');
      const stopBtn = h(document, 'button', 'tbtn btn-bad chat-stop-btn', isCoarsePointerNow() ? 'Stop' : 'Stop (Esc)');
      stopBtn.type = 'button';
      stopBtn.hidden = true;

      const submitBtn = h(document, 'button', 'tbtn btn-pri chat-submit-btn', 'Send');
      submitBtn.type = 'button';

      cacts.append(stopBtn, submitBtn);
      cbar.append(attachBtn, cacts);
      cbox.append(pillsEl, input, fileInput, cbar);

      const passiveNote = h(document, 'div', 'chat-passive-note', 'View only size: your desktop keeps its own size');
      passiveNote.hidden = true;

      comp.append(errEl, statusEl, cbox, passiveNote);
      chat.wrap.append(queueEl, comp);

      input.addEventListener('input', () => {
        c.draftText = input.value;
        if (c.error) { c.error = ''; }
        render(entry);
      });
      input.addEventListener('keydown', (ev) => {
        if (composerKeyAction(ev, { coarse: isCoarsePointerNow() }) === 'submit') {
          ev.preventDefault();
          ev.stopPropagation();
          submitDraft(entry);
        }
      });
      input.addEventListener('paste', (ev) => {
        const files = normalizeClipboardFiles(ev.clipboardData);
        if (!files.length) return;
        ev.preventDefault();
        ev.stopPropagation();
        stageFiles(entry, files);
      });
      attachBtn.addEventListener('click', () => openAttach(entry));
      fileInput.addEventListener('change', () => {
        const files = Array.from(fileInput.files || []);
        fileInput.value = '';
        if (files.length) stageFiles(entry, files);
      });
      submitBtn.addEventListener('click', () => submitDraft(entry));
      stopBtn.addEventListener('click', () => stopActive(entry));

      c.dom = {
        queueEl, comp, errEl, statusEl, pillsEl, input, fileInput, attachBtn, stopBtn, submitBtn, passiveNote,
        pillNodes: new Map(),
        queueMode: 'none',
        queueEditInput: null,
        queueLabelText: null,
        queueEditBtn: null,
        queueSendNowBtn: null,
        queueCancelBtn: null,
      };
      return c.dom;
    }

    function renderPills(entry, dom) {
      const c = entry.chat.composer;
      const nodes = dom.pillNodes;
      dom.pillsEl.hidden = !c.attachments.length;
      if (!c.attachments.length) {
        if (nodes.size) {
          dom.pillsEl.textContent = '';
          nodes.clear();
        }
        return;
      }
      const activeKeys = new Set(c.attachments.map((att) => att.path));
      for (const [key, node] of nodes.entries()) {
        if (!activeKeys.has(key)) {
          node.remove();
          nodes.delete(key);
        }
      }
      const md = window.DASH_TERM_CHAT_MD;
      for (let i = 0; i < c.attachments.length; i += 1) {
        const att = c.attachments[i];
        const key = att.path;
        let pill = nodes.get(key);
        if (!pill) {
          pill = h(document, 'span', 'chat-pill');
          const thumbUrl = att.thumbUrl || (md && typeof md.fileImageHref === 'function' ? md.fileImageHref(entry.id, att.path) : null);
          const isVideo = Boolean(md && typeof md.isVideoPath === 'function' && md.isVideoPath(att.path));
          const videoUrl = isVideo && md && typeof md.fileHref === 'function' ? md.fileHref(entry.id, att.path, null) : null;
          if (thumbUrl) {
            const thumbBtn = h(document, 'button', 'chat-pill-thumb-btn');
            thumbBtn.type = 'button';
            thumbBtn.setAttribute('aria-label', `Preview ${att.name}`);
            const img = h(document, 'img', 'chat-pill-thumb');
            img.src = thumbUrl;
            img.alt = att.name;
            thumbBtn.append(img);
            thumbBtn.addEventListener('click', () => openLightbox({ src: thumbUrl, alt: att.name, opener: thumbBtn }));
            pill.append(thumbBtn);
          } else if (videoUrl) {
            const vid = h(document, 'video', 'chat-pill-thumb chat-pill-video');
            vid.src = videoUrl;
            vid.preload = 'metadata';
            vid.muted = true;
            vid.autoplay = false;
            vid.removeAttribute('autoplay');
            vid.setAttribute('aria-label', `Preview ${att.name}`);
            pill.append(vid);
          }
          pill.append(h(document, 'span', 'chat-pill-name', att.name));
          const rm = h(document, 'button', 'chat-pill-rm', '×');
          rm.type = 'button';
          rm.setAttribute('aria-label', `Remove ${att.name}`);
          rm.addEventListener('click', () => {
            const idx = c.attachments.findIndex((a) => a.path === key);
            if (idx >= 0) c.attachments.splice(idx, 1);
            render(entry);
          });
          pill.append(rm);
          nodes.set(key, pill);
        }
        const current = dom.pillsEl.children[i] || null;
        if (current !== pill) dom.pillsEl.insertBefore(pill, current);
      }
    }

    function exitQueueEdit(entry, nextText) {
      const c = entry.chat.composer;
      if (!c.queued) return;
      c.queued = Object.assign({}, c.queued, {
        text: nextText !== undefined ? nextText : c.queued.text,
        editing: false,
      });
      c.error = '';
      syncAgentState(entry);
    }

    function saveQueueEdit(entry, editInput) {
      const c = entry.chat.composer;
      if (!c.queued) return;
      const nextText = editInput.value;
      if (!canSubmitDraft({ text: nextText, attachments: c.queued.attachments, uploading: false })) {
        c.error = 'Queued follow-up cannot be empty. Cancel it instead.';
        render(entry);
        return;
      }
      exitQueueEdit(entry, nextText);
    }

    function renderQueue(entry, dom) {
      const c = entry.chat.composer;
      const q = c.queued;
      dom.queueEl.hidden = !q;
      if (!q) {
        if (dom.queueMode !== 'none') {
          dom.queueEl.textContent = '';
          dom.queueMode = 'none';
          dom.queueEditInput = null;
          dom.queueLabelText = null;
          dom.queueEditBtn = null;
          dom.queueSendNowBtn = null;
          dom.queueCancelBtn = null;
        }
        return;
      }
      if (q.editing) {
        if (dom.queueMode !== 'edit') {
          dom.queueEl.textContent = '';
          dom.queueLabelText = null;
          dom.queueEditBtn = null;
          dom.queueSendNowBtn = null;
          dom.queueCancelBtn = null;
          const editInput = h(document, 'textarea', 'chat-queue-input');
          editInput.rows = 1;
          editInput.value = q.text;
          editInput.setAttribute('aria-label', 'Edit queued follow-up');
          applyChatInputAttrs(editInput);
          editInput.addEventListener('keydown', (ev) => {
            if (ev.key === 'Escape' && !ev.isComposing && ev.keyCode !== 229) {
              ev.preventDefault();
              ev.stopPropagation();
              exitQueueEdit(entry);
            } else if (composerKeyAction(ev, { coarse: isCoarsePointerNow() }) === 'submit') {
              ev.preventDefault();
              ev.stopPropagation();
              saveQueueEdit(entry, editInput);
            }
          });
          const acts = h(document, 'span', 'chat-queue-acts');
          const saveBtn = h(document, 'button', 'tbtn btn-pri chat-queue-save', 'Save');
          saveBtn.type = 'button';
          saveBtn.addEventListener('click', () => saveQueueEdit(entry, editInput));
          const cancelBtn = h(document, 'button', 'tbtn chat-queue-edit-cancel', 'Cancel');
          cancelBtn.type = 'button';
          cancelBtn.addEventListener('click', () => exitQueueEdit(entry));
          acts.append(saveBtn, cancelBtn);
          dom.queueEl.append(editInput, acts);
          dom.queueEditInput = editInput;
          dom.queueMode = 'edit';
          if (typeof actions.focusQuiet === 'function') actions.focusQuiet(editInput);
        }
        return;
      }
      if (dom.queueMode !== 'view') {
        dom.queueEl.textContent = '';
        dom.queueEditInput = null;
        const label = h(document, 'span', 'chat-queue-text');
        const labelText = document.createTextNode('');
        label.append(h(document, 'strong', '', 'Queued: '), labelText);
        const acts = h(document, 'span', 'chat-queue-acts');
        const editBtn = h(document, 'button', 'tbtn chat-queue-edit', 'Edit');
        editBtn.type = 'button';
        editBtn.addEventListener('click', () => {
          if (!c.queued) return;
          c.queued = Object.assign({}, c.queued, { editing: true });
          render(entry);
        });
        const sendNowBtn = h(document, 'button', 'tbtn chat-queue-send', 'Send now');
        sendNowBtn.type = 'button';
        sendNowBtn.addEventListener('click', () => dispatchQueued(entry));
        const cancelBtn = h(document, 'button', 'tbtn chat-queue-cancel', '×');
        cancelBtn.type = 'button';
        cancelBtn.setAttribute('aria-label', 'Cancel queued follow-up');
        cancelBtn.addEventListener('click', () => {
          c.queued = null;
          c.wasWorking = isWorkingState(agentStateOf(entry));
          c.error = '';
          render(entry);
        });
        acts.append(editBtn, sendNowBtn, cancelBtn);
        dom.queueEl.append(label, acts);
        dom.queueLabelText = labelText;
        dom.queueEditBtn = editBtn;
        dom.queueSendNowBtn = sendNowBtn;
        dom.queueCancelBtn = cancelBtn;
        dom.queueMode = 'view';
      }
      dom.queueLabelText.textContent = queueSummaryText(q);
      dom.queueEditBtn.disabled = c.sendingQueued;
      dom.queueSendNowBtn.disabled = c.sendingQueued || !isSessionWritable(entry);
      dom.queueCancelBtn.disabled = c.sendingQueued;
    }

    function render(entry) {
      const dom = ensureDom(entry);
      if (!dom) return;
      const c = entry.chat.composer;
      const session = sessionOf(entry.id);
      const working = isWorkingState(agentStateOf(entry));
      const writable = isSessionWritable(entry);
      const phone = Boolean(state.phoneLayout);
      const coarse = isCoarsePointerNow();
      const name = (session && (session.label || session.repo || session.cli)) || 'agent';

      dom.errEl.textContent = c.error;
      dom.errEl.hidden = !c.error;
      dom.statusEl.textContent = c.status;
      dom.statusEl.hidden = !c.status;

      if (dom.input.value !== c.draftText) dom.input.value = c.draftText;
      dom.input.rows = phone ? 1 : 2;
      if (coarse) dom.input.setAttribute('enterkeyhint', 'enter');
      else dom.input.removeAttribute('enterkeyhint');
      dom.input.placeholder = phone
        ? `Message ${name}`
        : `Message ${name}… Enter sends · Shift+Enter newline`;
      dom.input.disabled = !writable || c.sending;
      syncInputHeight(entry, dom);

      dom.attachBtn.textContent = phone ? '+ Photo / File' : '+ Attach';
      dom.attachBtn.disabled = !writable || c.uploading;

      dom.stopBtn.textContent = coarse ? 'Stop' : 'Stop (Esc)';
      dom.stopBtn.hidden = !working;
      dom.stopBtn.disabled = !writable || c.stopping;

      const hasQueued = Boolean(c.queued);
      dom.submitBtn.textContent = working ? 'Queue' : 'Send';
      const canSubmit = canSubmitDraft({ text: c.draftText, attachments: c.attachments, uploading: c.uploading });
      dom.submitBtn.disabled = !writable || c.sending || !canSubmit || (working && hasQueued);
      dom.submitBtn.title = working && hasQueued ? 'Edit, send now, or cancel the queued follow-up first.' : '';

      dom.passiveNote.hidden = !(phone && entry.passive);

      renderPills(entry, dom);
      renderQueue(entry, dom);
    }

    function openAttach(entry) {
      if (!isSessionWritable(entry) || entry.chat.composer.uploading) return;
      const dom = ensureDom(entry);
      if (dom && dom.fileInput) dom.fileInput.click();
    }

    function stageFiles(entry, files) {
      const c = entry.chat.composer;
      const list = Array.from(files || []);
      if (!list.length) return Promise.resolve();
      if (!isSessionWritable(entry)) {
        c.error = 'Cannot attach files while this session is unavailable.';
        render(entry);
        return Promise.resolve();
      }
      const uploadApi = window.DASH_TERM_UPLOAD;
      if (!uploadApi || typeof uploadApi.stageChatFiles !== 'function') {
        c.error = 'File upload helper is unavailable.';
        render(entry);
        return Promise.resolve();
      }
      const maxFiles = uploadApi.MAX_UPLOAD_FILES || 20;
      if (c.attachments.length + list.length > maxFiles) {
        c.error = `Select up to ${maxFiles} attachments per message.`;
        render(entry);
        return Promise.resolve();
      }
      if (c.uploading) {
        c.error = 'Wait for the current upload to finish.';
        render(entry);
        return Promise.resolve();
      }
      const seq = (c.uploadSeq += 1);
      const controller = new window.AbortController();
      c.uploading = true;
      c.uploadAbort = controller;
      c.error = '';
      c.status = `Uploading ${list.length} file${list.length === 1 ? '' : 's'}…`;
      render(entry);

      return uploadApi.stageChatFiles(entry.id, list, {
        signal: controller.signal,
        fetchJson: actions.fetchJson,
        isAlive: () => seq === c.uploadSeq && isSessionWritable(entry),
        onProgress: (msg) => {
          if (seq !== c.uploadSeq) return;
          c.status = msg;
          render(entry);
        },
        onStage: (items, warnings, stopped) => {
          if (seq !== c.uploadSeq) return;
          const seen = new Set(c.attachments.map((a) => a.path));
          const md = window.DASH_TERM_CHAT_MD;
          for (const item of items) {
            if (seen.has(item.path)) continue;
            seen.add(item.path);
            c.attachments.push({
              path: item.path,
              name: item.name || baseName(item.path),
              type: item.type || '',
              size: item.size || 0,
              thumbUrl: md && typeof md.fileImageHref === 'function' ? md.fileImageHref(entry.id, item.path) : null,
            });
          }
          c.uploading = false;
          c.uploadAbort = null;
          c.status = '';
          c.error = warnings.length ? warnings.join(' ') : (stopped ? 'Upload stopped.' : '');
          render(entry);
        },
      }).catch((err) => {
        if (seq !== c.uploadSeq) return;
        c.uploading = false;
        c.uploadAbort = null;
        c.status = '';
        c.error = err && err.message ? err.message : 'Upload failed.';
        render(entry);
      });
    }

    async function sendPayload(entry, item) {
      const c = entry.chat.composer;
      const body = buildSendBody({ text: item.text, attachments: item.attachments, paneId: c.paneId });
      return actions.postJson(`/api/terms/${encodeURIComponent(entry.id)}/chat/send`, body);
    }

    async function submitDraft(entry) {
      const c = entry.chat.composer;
      if (!isSessionWritable(entry) || c.sending) return;
      if (!canSubmitDraft({ text: c.draftText, attachments: c.attachments, uploading: c.uploading })) return;
      const working = isWorkingState(agentStateOf(entry));
      if (working) {
        if (c.queued) {
          c.error = 'A follow-up is already queued. Edit, send now, or cancel it first.';
          render(entry);
          return;
        }
        c.queued = { text: c.draftText, attachments: c.attachments.slice(), editing: false };
        c.draftText = '';
        c.attachments = [];
        c.error = '';
        c.wasWorking = true;
        render(entry);
        return;
      }
      const item = { text: c.draftText, attachments: c.attachments.slice() };
      c.sending = true;
      c.error = '';
      render(entry);
      let res;
      try {
        res = await sendPayload(entry, item);
      } catch (err) {
        if (entry.disposed) return;
        c.sending = false;
        c.error = err && err.message ? err.message : 'Could not send message.';
        render(entry);
        return;
      }
      if (entry.disposed) return;
      c.sending = false;
      if (!res || res.submitted === false || res.cancelled) {
        const why = res && res.reason ? ` (${res.reason})` : '';
        c.error = res && res.cancelled
          ? `Message was cancelled before submit${why}.`
          : `Message was not submitted${why}.`;
        render(entry);
        return;
      }
      c.draftText = '';
      c.attachments = [];
      c.error = '';
      if (typeof onBeforeSend === 'function') onBeforeSend(entry);
      render(entry);
      if (typeof onAfterSend === 'function') onAfterSend(entry);
    }

    async function dispatchQueued(entry) {
      const c = entry.chat.composer;
      // Atomic single-flight claim: prevents duplicate send from concurrent polls, settle hooks, or double-click.
      if (!c.queued || c.sendingQueued || c.queued.editing || !isSessionWritable(entry)) return;
      const item = c.queued;
      c.queued = null;
      c.sendingQueued = true;
      c.error = '';
      render(entry);
      let res;
      try {
        res = await sendPayload(entry, item);
      } catch (err) {
        if (entry.disposed) return;
        c.sendingQueued = false;
        if (!c.queued) c.queued = item;
        c.error = err && err.message ? err.message : 'Could not send queued follow-up.';
        render(entry);
        return;
      }
      if (entry.disposed) return;
      c.sendingQueued = false;
      if (!res || res.submitted === false || res.cancelled) {
        if (!c.queued) c.queued = item;
        const why = res && res.reason ? ` (${res.reason})` : '';
        c.error = res && res.cancelled
          ? `Queued follow-up was cancelled before submit${why}.`
          : `Queued follow-up was not submitted${why}.`;
        render(entry);
        return;
      }
      c.error = '';
      if (typeof onBeforeSend === 'function') onBeforeSend(entry);
      render(entry);
      if (typeof onAfterSend === 'function') onAfterSend(entry);
    }

    async function stopActive(entry) {
      const c = entry.chat.composer;
      if (!isSessionWritable(entry) || c.stopping) return;
      c.stopping = true;
      c.error = '';
      render(entry);
      const body = typeof c.paneId === 'string' && PANE_ID_RE.test(c.paneId) ? { paneId: c.paneId } : {};
      try {
        await actions.postJson(`/api/terms/${encodeURIComponent(entry.id)}/chat/stop`, body);
      } catch (err) {
        if (entry.disposed) return;
        c.stopping = false;
        c.error = err && err.message ? err.message : 'Could not stop agent.';
        render(entry);
        return;
      }
      if (entry.disposed) return;
      c.stopping = false;
      render(entry);
      if (typeof onAfterSend === 'function') onAfterSend(entry);
    }

    function syncAgentState(entry) {
      if (!entry || !entry.chat) return;
      const c = entry.chat.composer;
      const st = agentStateOf(entry);
      const working = isWorkingState(st);
      const canSettleSend = c.wasWorking && isSettledState(st)
        && entry.status !== 'disconnected' && entry.status !== 'error' && entry.status !== 'connecting';
      if (canSettleSend && c.queued && !c.queued.editing && !c.sendingQueued && !c.sending && isSessionWritable(entry)) {
        c.wasWorking = false;
        dispatchQueued(entry);
        return;
      }
      if (working) c.wasWorking = true;
      else if (st !== 'waiting' && !(c.queued && !c.sendingQueued)) c.wasWorking = false;
      if (isChatOpen(entry) || c.dom) render(entry);
    }

    function cancelUploads(entry, clearDraft) {
      const c = entry && entry.chat && entry.chat.composer;
      if (!c) return;
      c.uploadSeq += 1;
      if (c.uploadAbort) {
        c.uploadAbort.abort();
        c.uploadAbort = null;
      }
      c.uploading = false;
      c.status = '';
      if (clearDraft) c.attachments = [];
      if (c.dom) render(entry);
    }

    function handleEscape(entry) {
      const c = entry && entry.chat && entry.chat.composer;
      if (!c || !isChatOpen(entry)) return false;
      if (c.queued && c.queued.editing) {
        exitQueueEdit(entry);
        return true;
      }
      const dom = c.dom;
      if (dom && document.activeElement === dom.input && isWorkingState(agentStateOf(entry)) && isSessionWritable(entry)) {
        stopActive(entry);
        return true;
      }
      return false;
    }

    return {
      createComposerState,
      ensureDom,
      render,
      syncInputHeight,
      openAttach,
      stageFiles,
      submitDraft,
      dispatchQueued,
      stopActive,
      syncAgentState,
      cancelUploads,
      handleEscape,
    };
  }

  window.DASH_TERM_CHAT_COMPOSER = Object.freeze({
    composerKeyAction,
    isWorkingState,
    isSettledState,
    canSubmitDraft,
    buildSendBody,
    normalizeClipboardFiles,
    createComposerState,
    createTermChatComposer,
  });
})();

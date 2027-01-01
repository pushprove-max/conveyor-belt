// SPDX-License-Identifier: Apache-2.0
// Pure rules and per-pane multiline composer, staged attachment pills, Stop/Queue controls,
// and multi-message queued follow-up controller for the /terminal Chat overlay.
(() => {
  'use strict';

  const PANE_ID_RE = /^%[0-9]+$/;
  const MAX_INPUT_LINES = 8;
  const MAX_INPUT_VIEWPORT_RATIO = 0.4;
  const DESKTOP_FONT_PX = 12.5;
  const COARSE_FONT_PX = 16;
  const INPUT_LINE_HEIGHT_RATIO = 1.4;
  const {
    createChatInputBox,
  } = window.DASH_TERM_CHAT_INPUT;
  const {
    normalizeUserTextForMatch,
    userEventMatchesPending,
    holdsQueue,
  } = window.DASH_TERM_CHAT_PENDING;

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

  function createComposerState() {
    return {
      draftText: '',
      attachments: [],
      uploading: false,
      uploadSeq: 0,
      uploadAbort: null,
      sendingQueued: false,
      stopping: false,
      sendChain: null,
      queued: [],
      queueSeq: 0,
      wasWorking: false,
      error: '',
      status: '',
      paneId: null,
      lastQueuedCount: 0,
      pickers: null,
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

  function sendOutcome(res, label) {
    const checkError = (res && res.checkError) || '';
    if (res && res.reason === 'still-in-box') {
      return { ok: false, stuck: true, checkError, box: { paneId: res.paneId, boxId: res.boxId, unsure: res.unsure === true } };
    }
    if (!res || res.submitted === false || res.cancelled) {
      const why = res && res.reason ? ` (${res.reason})` : '';
      return {
        ok: false,
        error: res && res.cancelled
          ? `${label[0].toUpperCase()}${label.slice(1)} was cancelled before submit${why}.`
          : `${label[0].toUpperCase()}${label.slice(1)} was not submitted${why}.`,
      };
    }
    return { ok: true, confirmed: res.confirmed !== false, checkError };
  }

  function createTermChatComposer(deps) {
    const {
      state, actions, sessionOf, isChatOpen, agentStateOf, isSendWorking, openLightbox,
      onSendStart, onSendAccepted, onSendStuck, onSendFailed, onAfterSend, onInputResize, onAgentTurnState, onQueueChange,
    } = deps;

    function isEffectivelyWorking(entry) {
      return isWorkingState(agentStateOf(entry)) || Boolean(typeof isSendWorking === 'function' && isSendWorking(entry));
    }

    const pickers = window.DASH_TERM_PICKERS
      ? window.DASH_TERM_PICKERS.createTermPickers({
        state,
        actions,
        sessionOf,
        isSessionWritable,
        isEffectivelyWorking,
        isSendingQueued: (entry) => Boolean(entry && entry.chat && entry.chat.composer && entry.chat.composer.sendingQueued),
        submitTextNow: (entry, text) => submitTextNow(entry, text),
      })
      : null;

    function syncTextareaHeight(entry, input) {
      if (!input) return;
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

    function syncInputHeight(entry, dom) {
      const targetDom = dom || (entry && entry.chat && entry.chat.composer && entry.chat.composer.dom);
      if (!targetDom) return;
      if (targetDom.input) syncTextareaHeight(entry, targetDom.input);
      if (targetDom.queueRows) {
        for (const rec of targetDom.queueRows.values()) {
          if (rec.editInput) syncTextareaHeight(entry, rec.editInput);
        }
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
      queueEl.setAttribute('aria-label', 'Queued follow-ups');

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

      const input = createChatInputBox(document, 'chat-input', 'Chat message', {
        onPasteFiles: (ev, clipboardData) => {
          const files = normalizeClipboardFiles(clipboardData);
          if (!files.length) return false;
          ev.preventDefault();
          ev.stopPropagation();
          stageFiles(entry, files);
          return true;
        },
      });
      input.rows = state.phoneLayout ? 1 : 2;

      const fileInput = h(document, 'input', 'chat-attach-input');
      fileInput.type = 'file';
      fileInput.multiple = true;
      fileInput.hidden = true;

      const cbar = h(document, 'div', 'chat-cbar');
      const attachBtn = h(document, 'button', 'tbtn chat-attach-btn');
      attachBtn.type = 'button';
      attachBtn.append(window.DASH_TERM_CHAT_RUN.kindSvg(document, 'attach', 'chat-attach-icon'));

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
        if (pickers) pickers.handleInput(entry, c.dom);
      });
      input.addEventListener('keydown', (ev) => {
        if (pickers && pickers.handleKeydown(entry, ev)) return;
        if (composerKeyAction(ev, { coarse: isCoarsePointerNow() }) === 'submit') {
          ev.preventDefault();
          ev.stopPropagation();
          submitDraft(entry);
        }
      });
      cbox.addEventListener('click', (ev) => {
        if (ev.target !== cbox || input.disabled) return;
        if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusInto === 'function') {
          window.DASH_FOCUS.focusInto(input);
        }
        const end = input.value.length;
        input.setSelectionRange(end, end);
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
        queueRows: new Map(),
        queueSig: '',
      };
      if (pickers) pickers.attach(entry, c.dom);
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

    function exitQueueEdit(entry, itemId, nextText) {
      const c = entry.chat.composer;
      const idx = c.queued.findIndex((q) => q.id === itemId);
      if (idx < 0) return;
      const cur = c.queued[idx];
      c.queued[idx] = Object.assign({}, cur, {
        text: nextText !== undefined ? nextText : cur.text,
        editing: false,
      });
      c.error = '';
      syncAgentState(entry);
    }

    function saveQueueEdit(entry, itemId, editInput) {
      const c = entry.chat.composer;
      const cur = c.queued.find((q) => q.id === itemId);
      if (!cur) return;
      const nextText = editInput.value;
      if (!canSubmitDraft({ text: nextText, attachments: cur.attachments, uploading: false })) {
        c.error = 'Queued follow-up cannot be empty. Cancel it instead.';
        render(entry);
        return;
      }
      exitQueueEdit(entry, itemId, nextText);
    }

    function renderQueue(entry, dom) {
      const c = entry.chat.composer;
      const list = c.queued;
      const rows = dom.queueRows;
      dom.queueEl.hidden = !list.length;
      const anyEditing = list.some((q) => q.editing);
      dom.queueEl.classList.toggle('is-editing', anyEditing);
      const nextSig = list.map((q) => `${q.id}:${q.editing ? 1 : 0}`).join(',');
      const layoutChanged = nextSig !== dom.queueSig;
      dom.queueSig = nextSig;

      if (!list.length) {
        if (rows.size) {
          dom.queueEl.textContent = '';
          rows.clear();
        }
        if (layoutChanged && typeof onInputResize === 'function') onInputResize(entry);
        return;
      }

      const activeIds = new Set(list.map((q) => q.id));
      for (const [id, rec] of rows.entries()) {
        if (!activeIds.has(id)) {
          rec.rowEl.remove();
          rows.delete(id);
        }
      }

      const coarse = isCoarsePointerNow();
      const writable = isSessionWritable(entry);
      const toFocus = [];

      for (let i = 0; i < list.length; i += 1) {
        const q = list[i];
        let rec = rows.get(q.id);
        if (!rec) {
          const rowEl = h(document, 'div', 'chat-queue-row');
          rowEl.dataset.queueId = String(q.id);
          rec = { rowEl, mode: 'none', editInput: null, labelText: null, editBtn: null, sendNowBtn: null, cancelBtn: null };
          rows.set(q.id, rec);
        }
        const current = dom.queueEl.children[i] || null;
        if (current !== rec.rowEl) dom.queueEl.insertBefore(rec.rowEl, current);

        if (q.editing) {
          rec.rowEl.classList.add('is-editing');
          if (rec.mode !== 'edit') {
            rec.rowEl.textContent = '';
            rec.labelText = null;
            rec.editBtn = null;
            rec.sendNowBtn = null;
            rec.cancelBtn = null;
            const editInput = createChatInputBox(document, 'chat-queue-input', 'Edit queued follow-up');
            editInput.rows = 1;
            editInput.value = q.text;
            editInput.disabled = !writable;
            if (coarse) editInput.setAttribute('enterkeyhint', 'enter');
            editInput.addEventListener('input', () => syncTextareaHeight(entry, editInput));
            editInput.addEventListener('keydown', (ev) => {
              if (ev.key === 'Escape' && !ev.isComposing && ev.keyCode !== 229) {
                ev.preventDefault();
                ev.stopPropagation();
                exitQueueEdit(entry, q.id);
              } else if (composerKeyAction(ev, { coarse: isCoarsePointerNow() }) === 'submit') {
                ev.preventDefault();
                ev.stopPropagation();
                saveQueueEdit(entry, q.id, editInput);
              }
            });
            const acts = h(document, 'span', 'chat-queue-acts');
            const saveBtn = h(document, 'button', 'tbtn btn-pri chat-queue-save', 'Save');
            saveBtn.type = 'button';
            saveBtn.addEventListener('click', () => saveQueueEdit(entry, q.id, editInput));
            const cancelBtn = h(document, 'button', 'tbtn chat-queue-edit-cancel', 'Cancel');
            cancelBtn.type = 'button';
            cancelBtn.addEventListener('click', () => exitQueueEdit(entry, q.id));
            acts.append(saveBtn, cancelBtn);
            rec.rowEl.append(editInput, acts);
            rec.editInput = editInput;
            rec.mode = 'edit';
            syncTextareaHeight(entry, editInput);
            toFocus.push(editInput);
          } else if (rec.editInput) {
            rec.editInput.disabled = !writable;
            if (coarse) rec.editInput.setAttribute('enterkeyhint', 'enter');
            else rec.editInput.removeAttribute('enterkeyhint');
            syncTextareaHeight(entry, rec.editInput);
          }
          continue;
        }

        rec.rowEl.classList.remove('is-editing');
        if (rec.mode !== 'view') {
          rec.rowEl.textContent = '';
          rec.editInput = null;
          const label = h(document, 'span', 'chat-queue-text');
          const labelText = document.createTextNode('');
          label.append(h(document, 'strong', '', 'Queued: '), labelText);
          const acts = h(document, 'span', 'chat-queue-acts');
          const editBtn = h(document, 'button', 'tbtn chat-queue-edit', 'Edit');
          editBtn.type = 'button';
          editBtn.addEventListener('click', () => {
            const idx = c.queued.findIndex((item) => item.id === q.id);
            if (idx < 0) return;
            c.queued[idx] = Object.assign({}, c.queued[idx], { editing: true });
            render(entry);
          });
          const sendNowBtn = h(document, 'button', 'tbtn chat-queue-send', 'Send now');
          sendNowBtn.type = 'button';
          sendNowBtn.addEventListener('click', () => dispatchQueued(entry, q.id));
          const cancelBtn = h(document, 'button', 'tbtn chat-queue-cancel', '×');
          cancelBtn.type = 'button';
          cancelBtn.setAttribute('aria-label', 'Cancel queued follow-up');
          cancelBtn.addEventListener('click', () => {
            const idx = c.queued.findIndex((item) => item.id === q.id);
            if (idx >= 0) c.queued.splice(idx, 1);
            if (!c.queued.length) c.wasWorking = isWorkingState(agentStateOf(entry));
            c.error = '';
            render(entry);
          });
          acts.append(editBtn, sendNowBtn, cancelBtn);
          rec.rowEl.append(label, acts);
          rec.labelText = labelText;
          rec.editBtn = editBtn;
          rec.sendNowBtn = sendNowBtn;
          rec.cancelBtn = cancelBtn;
          rec.mode = 'view';
        }
        rec.labelText.textContent = queueSummaryText(q);
        rec.editBtn.disabled = c.sendingQueued;
        rec.sendNowBtn.disabled = c.sendingQueued || !writable || holdsQueue(entry.chat);
        rec.cancelBtn.disabled = c.sendingQueued;
      }

      for (const el of toFocus) {
        if (typeof actions.focusQuiet === 'function') actions.focusQuiet(el);
        if (typeof el.setSelectionRange === 'function') {
          const end = el.value.length;
          el.setSelectionRange(end, end);
        }
      }
      if (layoutChanged && typeof onInputResize === 'function') onInputResize(entry);
    }

    function render(entry) {
      const dom = ensureDom(entry);
      if (!dom) return;
      const c = entry.chat.composer;
      const session = sessionOf(entry.id);
      const working = isEffectivelyWorking(entry);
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
      dom.input.disabled = !writable;
      syncTextareaHeight(entry, dom.input);

      const attachLabel = phone ? 'Attach a photo or file' : 'Attach a file';
      dom.attachBtn.setAttribute('aria-label', attachLabel);
      dom.attachBtn.title = attachLabel;
      dom.attachBtn.disabled = !writable || c.uploading;

      dom.stopBtn.textContent = coarse ? 'Stop' : 'Stop (Esc)';
      dom.stopBtn.hidden = !working;
      dom.stopBtn.disabled = !writable || c.stopping;

      const shouldQueue = working || c.queued.length > 0 || holdsQueue(entry.chat);
      dom.submitBtn.textContent = shouldQueue ? 'Queue' : 'Send';
      const canSubmit = canSubmitDraft({ text: c.draftText, attachments: c.attachments, uploading: c.uploading });
      dom.submitBtn.disabled = !writable || !canSubmit;
      dom.submitBtn.title = '';

      dom.passiveNote.hidden = true;

      renderPills(entry, dom);
      renderQueue(entry, dom);
      if (pickers) pickers.render(entry, dom);
      if (c.lastQueuedCount !== c.queued.length) {
        c.lastQueuedCount = c.queued.length;
        if (typeof onQueueChange === 'function') onQueueChange(entry);
      }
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

    async function sendPayload(entry, item, enterOnly) {
      // Send again goes to the pane and the box that hold the text, also when the session shows another pane now.
      const paneId = enterOnly ? item.paneId : entry.chat.composer.paneId;
      const body = buildSendBody({ text: item.text, attachments: item.attachments, paneId });
      if (enterOnly) body.boxId = item.boxId;
      return actions.postJson(`/api/terms/${encodeURIComponent(entry.id)}/chat/send`, body);
    }

    // The outcome is one of: ok (Enter was sent), stuck (the text is still in the CLI's input box), held (not sent, an
    // earlier message must go first), or an error. enterOnly: Send again.
    function enqueueSend(entry, item, label, { enterOnly = false } = {}) {
      const c = entry.chat.composer;
      const run = async () => {
        if (!enterOnly && holdsQueue(entry.chat)) return { ok: false, held: true };
        let res;
        try {
          res = await sendPayload(entry, item, enterOnly);
        } catch (err) {
          return { ok: false, error: err && err.message ? err.message : `Could not send ${label}.` };
        }
        return sendOutcome(res, label);
      };
      const next = c.sendChain ? c.sendChain.then(run, run) : run();
      const tail = next.then(() => {}, () => {});
      c.sendChain = tail;
      tail.then(() => { if (c.sendChain === tail) c.sendChain = null; });
      return next;
    }

    function restoreFailedDraft(c, item) {
      if (item.text) {
        c.draftText = c.draftText ? `${item.text}\n${c.draftText}` : item.text;
      }
      if (Array.isArray(item.attachments) && item.attachments.length) {
        const seen = new Set(c.attachments.map((a) => a.path));
        const prepend = item.attachments.filter((a) => a && a.path && !seen.has(a.path));
        if (prepend.length) c.attachments = prepend.concat(c.attachments);
      }
    }

    // Gives the outcome to the message's bubble. False when the message is not in the terminal, so its text must go back.
    function settleSend(entry, pendingId, outcome) {
      if (outcome.ok) onSendAccepted(entry, pendingId, outcome);
      else if (outcome.stuck) onSendStuck(entry, pendingId, outcome);
      else {
        onSendFailed(entry, pendingId);
        entry.chat.composer.error = outcome.held ? '' : outcome.error;
      }
      return outcome.ok || Boolean(outcome.stuck);
    }

    function queueItem(c, item) {
      c.queueSeq += 1;
      c.queued.push({ id: c.queueSeq, text: item.text, attachments: item.attachments, editing: false });
    }

    // Sends Enter alone for a message that is still in the CLI's input box. After an error it is still there.
    async function sendAgain(entry, pending) {
      const c = entry.chat.composer;
      c.error = '';
      render(entry);
      const outcome = await enqueueSend(entry, pending, 'message', { enterOnly: true });
      if (entry.disposed) return;
      if (outcome.ok) onSendAccepted(entry, pending.id, outcome);
      else {
        onSendStuck(entry, pending.id, { checkError: outcome.checkError || '', box: outcome.box });
        c.error = outcome.error || '';
      }
      render(entry);
    }

    async function submitTextNow(entry, text) {
      const c = entry.chat.composer;
      if (!isSessionWritable(entry) || isEffectivelyWorking(entry) || c.sendingQueued) {
        return { ok: false, error: 'The session is busy or no longer available.' };
      }
      const clean = typeof text === 'string' ? text : '';
      if (!clean.trim()) return;
      const item = { text: clean, attachments: [] };
      c.error = '';
      const pendingId = onSendStart(entry, item);
      render(entry);
      const outcome = await enqueueSend(entry, item, 'command');
      if (!isSessionWritable(entry) || entry.chat?.composer !== c) return outcome;
      settleSend(entry, pendingId, outcome);
      if (outcome.held) c.error = 'Command was not sent: the message before it is not confirmed.';
      render(entry);
      return outcome.held ? { ...outcome, error: c.error } : outcome;
    }

    async function submitDraft(entry) {
      const c = entry.chat.composer;
      if (!isSessionWritable(entry)) return;
      if (!canSubmitDraft({ text: c.draftText, attachments: c.attachments, uploading: c.uploading })) return;
      const realWorking = isWorkingState(agentStateOf(entry));
      const working = realWorking || Boolean(typeof isSendWorking === 'function' && isSendWorking(entry));
      const held = holdsQueue(entry.chat);
      const item = { text: c.draftText, attachments: c.attachments.slice() };
      c.draftText = '';
      c.attachments = [];
      c.error = '';
      if (working || c.queued.length > 0 || held) {
        queueItem(c, item);
        // wasWorking lets the next settled state send the queue.
        if (realWorking || held) c.wasWorking = true;
        render(entry);
        return;
      }
      const pendingId = onSendStart(entry, item);
      render(entry);
      const outcome = await enqueueSend(entry, item, 'message');
      if (entry.disposed) return;
      if (!settleSend(entry, pendingId, outcome)) {
        if (outcome.held) {
          queueItem(c, item);
          c.wasWorking = true;
        } else restoreFailedDraft(c, item);
      }
      render(entry);
    }

    async function dispatchQueued(entry, itemId) {
      const c = entry.chat.composer;
      // Atomic single-flight claim: prevents duplicate send from concurrent polls, settle hooks, or double-click.
      if (!c.queued.length || c.sendingQueued || !isSessionWritable(entry) || holdsQueue(entry.chat)) return;
      const idx = itemId !== undefined ? c.queued.findIndex((q) => q.id === itemId) : 0;
      if (idx < 0) return;
      const item = c.queued[idx];
      if (item.editing) return;
      c.queued.splice(idx, 1);
      c.sendingQueued = true;
      c.error = '';
      const pendingId = onSendStart(entry, item);
      render(entry);
      const outcome = await enqueueSend(entry, item, 'queued follow-up');
      if (entry.disposed) return;
      c.sendingQueued = false;
      c.error = '';
      if (!settleSend(entry, pendingId, outcome)) {
        c.queued.splice(Math.min(idx, c.queued.length), 0, item);
        if (outcome.held) c.wasWorking = true;
      }
      render(entry);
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
      const sendWorking = Boolean(typeof isSendWorking === 'function' && isSendWorking(entry));
      const healthy = entry.status !== 'disconnected' && entry.status !== 'error' && entry.status !== 'connecting';
      if (typeof onAgentTurnState === 'function') onAgentTurnState(entry, st, healthy);
      const canSettleSend = c.wasWorking && isSettledState(st) && !sendWorking && healthy;
      const head = c.queued[0] || null;
      if (canSettleSend && head && !head.editing && !c.sendingQueued && isSessionWritable(entry) && !holdsQueue(entry.chat)) {
        c.wasWorking = false;
        dispatchQueued(entry, head.id);
        return;
      }
      if (working) c.wasWorking = true;
      else if (st !== 'waiting' && !(c.queued.length > 0 && !c.sendingQueued)) c.wasWorking = false;
      if (isChatOpen(entry) || c.dom) render(entry);
    }

    function cancelUploads(entry, clearDraft) {
      const c = entry && entry.chat && entry.chat.composer;
      if (!c) return;
      if (pickers) pickers.dispose(entry);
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
      if (pickers && pickers.handleEscape(entry)) return true;
      const dom = c.dom;
      const editingItem = c.queued.find((q) => q.editing && dom && dom.queueRows && dom.queueRows.get(q.id)?.editInput === document.activeElement)
        || c.queued.find((q) => q.editing);
      if (editingItem) {
        exitQueueEdit(entry, editingItem.id);
        return true;
      }
      if (dom && document.activeElement === dom.input && isEffectivelyWorking(entry) && isSessionWritable(entry)) {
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
      sendCommand: submitTextNow,
      sendAgain,
      dispatchQueued,
      stopActive,
      syncAgentState,
      cancelUploads,
      handleEscape,
    };
  }

  window.DASH_TERM_CHAT_COMPOSER = Object.freeze({
    sendOutcome,
    composerKeyAction,
    isWorkingState,
    isSettledState,
    canSubmitDraft,
    buildSendBody,
    normalizeClipboardFiles,
    normalizeUserTextForMatch,
    userEventMatchesPending,
    createComposerState,
    createTermChatComposer,
  });
})();

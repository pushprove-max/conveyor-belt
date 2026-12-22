// SPDX-License-Identifier: Apache-2.0
// Clipboard copy/paste and local image upload controller for /terminal (#3835).
(() => {
  'use strict';

  const IMAGE_TYPES = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp']);
  const CLIPBOARD_READ_UNAVAILABLE = 'Clipboard read is unavailable. Paste directly into the terminal or allow clipboard access.';
  const CLIPBOARD_EMPTY = 'The clipboard has no text or image to paste.';
  const COPY_OK_NOTICE = 'Copied selected text.';
  const COPY_FAIL_NOTICE = 'Clipboard write is unavailable. Allow clipboard access and try again.';

  function normalizeImageType(raw) {
    if (typeof raw !== 'string') return '';
    const mime = raw.split(';', 1)[0].trim().toLowerCase();
    return IMAGE_TYPES.has(mime) ? mime : '';
  }

  function findClipboardImageItem(clipboardData) {
    const items = clipboardData && clipboardData.items;
    if (!items || typeof items.length !== 'number') return null;
    for (let i = 0; i < items.length; i += 1) {
      const item = items[i];
      const type = item ? normalizeImageType(item.type) : '';
      if (type && typeof item.getAsFile === 'function') return { item, type };
    }
    return null;
  }

  async function uploadAndPasteImage(ctx, entry, blob, mimeType) {
    const ui = window.DASH_TERM_UI;
    const { state, actions } = ctx;
    const targetId = entry.id;
    const type = normalizeImageType(mimeType || (blob && blob.type));
    if (!type || !blob) return;
    let data;
    try {
      data = await actions.fetchJson(`/api/terms/${encodeURIComponent(targetId)}/image`, {
        method: 'POST',
        headers: { 'Content-Type': type },
        body: blob,
      });
    } catch (err) {
      if (state.activeId !== targetId) return;
      actions.showNotice(err && err.message ? err.message : 'Could not paste image.', targetId, true);
      return;
    }
    if (ui.isInputBlocked(ctx) || state.activeId !== targetId) return;
    const liveEntry = ui.activeEntryOf(state);
    if (!ui.isEntryConnected(liveEntry) || !liveEntry.adapter) return;
    const filePath = data && typeof data.path === 'string' ? data.path : '';
    if (!filePath) {
      actions.showNotice('Server returned no image path.', targetId, true);
      return;
    }
    liveEntry.adapter.paste(`${filePath} `);
  }

  function isFindBarTarget(ctx, target) {
    return Boolean(target && ctx.els && ctx.els.findBar && ctx.els.findBar.contains(target));
  }

  function pasteShortcutAction(ev, isMac) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return null;
    if (!ev.ctrlKey || ev.altKey || ev.metaKey) return null;
    const key = typeof ev.key === 'string' ? ev.key.toLowerCase() : '';
    if (key !== 'v') return null;
    if (ev.shiftKey) return 'clipboard';
    return isMac ? 'clipboard' : 'native';
  }

  function handlePasteEvent(ctx, ev) {
    const ui = window.DASH_TERM_UI;
    if (ui.isInputBlocked(ctx) || isFindBarTarget(ctx, ev.target)) return;
    const entry = ui.activeEntryOf(ctx.state);
    const session = ui.activeSessionOf(ctx.state);
    if (!session || !ui.isEntryConnected(entry) || !entry.adapter) return;
    const imgMatch = findClipboardImageItem(ev.clipboardData);
    if (imgMatch) {
      ev.preventDefault();
      ev.stopPropagation();
      const blob = imgMatch.item.getAsFile();
      if (blob) uploadAndPasteImage(ctx, entry, blob, imgMatch.type);
      return;
    }
    const raw = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
      ? ev.clipboardData.getData('text/plain')
      : '';
    const info = ui.splitPasteLines(raw);
    if (!info.isMultiline) return;
    ev.preventDefault();
    ev.stopPropagation();
    entry.adapter.paste(info.text);
  }

  async function writeClipboardText(text) {
    const clip = window.navigator && window.navigator.clipboard;
    if (!clip || typeof clip.writeText !== 'function') return false;
    try {
      await clip.writeText(text);
    } catch {
      return false;
    }
    return true;
  }

  async function handleTouchCopy(ctx) {
    const ui = window.DASH_TERM_UI;
    const { state, actions } = ctx;
    const entry = ui.activeEntryOf(state);
    if (ui.isInputBlocked(ctx) || !ui.isEntryConnected(entry) || !entry.adapter) return;
    const targetId = entry.id;
    const text = entry.adapter.getSelection();
    if (!text) {
      actions.showNotice('No text selected. Press and hold on the terminal to select text.');
      return;
    }
    const copied = await writeClipboardText(text);
    if (ui.isInputBlocked(ctx) || state.activeId !== targetId) return;
    if (!copied) {
      const liveEntry = ui.activeEntryOf(state);
      const show = () => actions.showNotice(COPY_FAIL_NOTICE, null, true);
      if (liveEntry && liveEntry.adapter && typeof liveEntry.adapter.preserveTouchSelection === 'function') {
        liveEntry.adapter.preserveTouchSelection(show);
      } else {
        show();
      }
      return;
    }
    actions.showNotice(COPY_OK_NOTICE);
  }

  async function readClipboardItem(items) {
    if (!Array.isArray(items)) return null;
    for (const item of items) {
      const types = item && Array.isArray(item.types) ? item.types : [];
      if (!item || typeof item.getType !== 'function') continue;
      for (const rawType of types) {
        const type = normalizeImageType(rawType);
        if (type) {
          const blob = await item.getType(rawType);
          if (blob) return { kind: 'image', blob, type };
        }
      }
    }
    for (const item of items) {
      const types = item && Array.isArray(item.types) ? item.types : [];
      if (!item || typeof item.getType !== 'function') continue;
      if (types.includes('text/plain')) {
        const blob = await item.getType('text/plain');
        const text = blob ? await blob.text() : '';
        return text ? { kind: 'text', text } : null;
      }
    }
    return null;
  }

  function startClipboardRead(clip) {
    const useRead = Boolean(clip && typeof clip.read === 'function');
    if (!useRead && (!clip || typeof clip.readText !== 'function')) return null;
    try {
      return { useRead, promise: useRead ? clip.read() : clip.readText() };
    } catch {
      return null;
    }
  }

  async function handleTouchPaste(ctx) {
    const ui = window.DASH_TERM_UI;
    const { state, actions } = ctx;
    const entry = ui.activeEntryOf(state);
    if (ui.isInputBlocked(ctx) || !ui.isEntryConnected(entry)) return;
    const targetId = entry.id;
    const pending = startClipboardRead(window.navigator && window.navigator.clipboard);
    if (!pending) {
      actions.showNotice(CLIPBOARD_READ_UNAVAILABLE, null, true);
      return;
    }
    let result;
    try {
      if (pending.useRead) {
        result = await readClipboardItem(await pending.promise);
      } else {
        const raw = await pending.promise;
        result = typeof raw === 'string' && raw ? { kind: 'text', text: raw } : null;
      }
    } catch {
      actions.showNotice(CLIPBOARD_READ_UNAVAILABLE, null, true);
      return;
    }
    if (ui.isInputBlocked(ctx) || state.activeId !== targetId) return;
    const liveEntry = ui.activeEntryOf(state);
    const session = ui.activeSessionOf(state);
    if (!session || !ui.isEntryConnected(liveEntry)) return;
    if (!result) {
      actions.showNotice(CLIPBOARD_EMPTY);
      return;
    }
    if (!liveEntry.adapter) return;
    if (result.kind === 'image') {
      await uploadAndPasteImage(ctx, liveEntry, result.blob, result.type);
    } else {
      liveEntry.adapter.paste(result.text);
    }
  }

  function handlePasteShortcut(ctx, ev) {
    const ui = window.DASH_TERM_UI;
    const action = pasteShortcutAction(ev, window.DASH_TERM_FIND.isMacPlatform(window));
    if (!action) return true;
    if (ui.isEditableOutsidePanes(ctx, ev.target) || isFindBarTarget(ctx, ev.target)) return false;
    if (ui.isInputBlocked(ctx)) {
      if (typeof ev.preventDefault === 'function') ev.preventDefault();
      return false;
    }
    if (action === 'native') return false;
    if (typeof ev.preventDefault === 'function') ev.preventDefault();
    handleTouchPaste(ctx);
    return false;
  }

  window.DASH_TERM_PASTE = Object.freeze({
    IMAGE_TYPES,
    COPY_OK_NOTICE,
    COPY_FAIL_NOTICE,
    normalizeImageType,
    findClipboardImageItem,
    uploadAndPasteImage,
    pasteShortcutAction,
    handlePasteEvent,
    handlePasteShortcut,
    writeClipboardText,
    handleTouchCopy,
    handleTouchPaste,
  });
})();

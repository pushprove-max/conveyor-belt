// SPDX-License-Identifier: Apache-2.0
// Clipboard copy/paste and local image upload controller for /terminal (#3835).
(() => {
  'use strict';

  const IMAGE_TYPES = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp']);
  const COPY_OK_NOTICE = 'Copied selected text.';
  const COPY_FAIL_NOTICE = 'Clipboard write is unavailable. Allow clipboard access and try again.';

  function normalizeMimeType(raw) {
    return typeof raw === 'string' ? raw.split(';', 1)[0].trim().toLowerCase() : '';
  }

  function normalizeImageType(raw) {
    const mime = normalizeMimeType(raw);
    return IMAGE_TYPES.has(mime) ? mime : '';
  }

  function parseUriList(raw) {
    return raw.split(/\r\n?|\n/).map(line => line.trim())
      .filter(line => line && !line.startsWith('#')).join('\n');
  }

  function readClipboardDataText(clipboardData) {
    if (!clipboardData || typeof clipboardData.getData !== 'function') return { text: '' };
    const text = clipboardData.getData('text/plain');
    if (text) return { text };
    return { text: parseUriList(clipboardData.getData('text/uri-list') || ''), uriList: true };
  }

  function findClipboardImageItem(clipboardData) {
    if (!clipboardData) return null;
    for (const item of Array.from(clipboardData.items || [])) {
      const type = item ? normalizeImageType(item.type) : '';
      if (!type || typeof item.getAsFile !== 'function') continue;
      const blob = item.getAsFile();
      if (blob && blob.size !== 0) return { blob, type };
    }
    for (const blob of Array.from(clipboardData.files || [])) {
      const type = blob && normalizeImageType(blob.type);
      if (type && blob.size !== 0) return { blob, type };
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
      uploadAndPasteImage(ctx, entry, imgMatch.blob, imgMatch.type);
      return;
    }
    const { text, uriList } = readClipboardDataText(ev.clipboardData);
    const info = ui.splitPasteLines(text);
    if (!text || (!uriList && !info.isMultiline)) return;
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

  async function readRepresentation(item, rawType, type) {
    const blob = await item.getType(rawType);
    if (!blob || blob.size === 0) return null;
    if (IMAGE_TYPES.has(type)) return { kind: 'image', blob, type };
    const raw = await blob.text();
    const text = type === 'text/uri-list' ? parseUriList(raw) : raw;
    return text ? { kind: 'text', text } : null;
  }

  async function readClipboardItem(items) {
    if (!Array.isArray(items)) return null;
    let firstFailure;
    for (const wanted of ['image', 'text/plain', 'text/uri-list']) {
      for (const item of items) {
        if (!item || !Array.isArray(item.types) || typeof item.getType !== 'function') continue;
        for (const rawType of item.types) {
          const type = normalizeMimeType(rawType);
          if (wanted === 'image' ? !IMAGE_TYPES.has(type) : type !== wanted) continue;
          let result;
          try {
            result = await readRepresentation(item, rawType, type);
          } catch (error) {
            firstFailure ??= { error };
            continue;
          }
          if (result) return result;
        }
      }
    }
    if (firstFailure) throw firstFailure.error;
    return null;
  }

  let pasteReadSeq = 0;

  function startClipboardRead(clip) {
    const useRead = Boolean(clip && typeof clip.read === 'function');
    if (!useRead && (!clip || typeof clip.readText !== 'function')) {
      return { missing: true };
    }
    try {
      return { useRead, promise: useRead ? clip.read() : clip.readText() };
    } catch (err) {
      return { error: err };
    }
  }

  function isPasteReadStale(ctx, targetId, entry, seq) {
    const ui = window.DASH_TERM_UI;
    const { state } = ctx;
    if (seq !== pasteReadSeq || state.unloading || !state.unlocked) return true;
    if (entry.disposed || state.tabs.get(targetId) !== entry) return true;
    if (ui.isInputBlocked(ctx) || state.activeId !== targetId) return true;
    const liveEntry = ui.activeEntryOf(state);
    return !ui.activeSessionOf(state) || !ui.isEntryConnected(liveEntry);
  }

  async function handleTouchPaste(ctx) {
    const ui = window.DASH_TERM_UI;
    const pasteBox = window.DASH_TERM_PASTEBOX;
    const { state } = ctx;
    const entry = ui.activeEntryOf(state);
    if (ui.isInputBlocked(ctx) || !ui.isEntryConnected(entry)) return;
    const targetId = entry.id;
    const seq = (pasteReadSeq += 1);
    const pending = startClipboardRead(window.navigator && window.navigator.clipboard);
    if (pending.missing) {
      pasteBox.openPasteBox(ctx, targetId, pasteBox.NO_CLIPBOARD_REASON);
      return;
    }
    if ('error' in pending) {
      pasteBox.openPasteBox(ctx, targetId, pending.error);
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
    } catch (err) {
      if (isPasteReadStale(ctx, targetId, entry, seq)) return;
      pasteBox.openPasteBox(ctx, targetId, err);
      return;
    }
    if (isPasteReadStale(ctx, targetId, entry, seq)) return;
    if (!result) {
      pasteBox.openPasteBox(ctx, targetId, pasteBox.EMPTY_CLIPBOARD_REASON);
      return;
    }
    const liveEntry = ui.activeEntryOf(state);
    if (!liveEntry || !liveEntry.adapter) return;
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
    readClipboardDataText,
    uploadAndPasteImage,
    pasteShortcutAction,
    handlePasteEvent,
    handlePasteShortcut,
    writeClipboardText,
    handleTouchCopy,
    handleTouchPaste,
  });
})();

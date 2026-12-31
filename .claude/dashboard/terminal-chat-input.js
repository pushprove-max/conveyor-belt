// SPDX-License-Identifier: Apache-2.0
// Plain-text contenteditable textbox wrapper for /terminal Chat composer and queued follow-up edit boxes.
// Loaded before terminal-chat-composer.js so neither input is a form field (avoids iOS AutoFill Contact).
(() => {
  'use strict';

  const BLOCK_TAGS = new Set(['DIV', 'P', 'LI', 'BLOCKQUOTE', 'PRE', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6']);
  const SKIP_TAGS = new Set(['STYLE', 'SCRIPT', 'NOSCRIPT', 'TEMPLATE']);

  function normalizePlainText(raw) {
    return String(raw || '').replace(/\r\n?/g, '\n').replace(/\u00a0/g, ' ');
  }

  function isOnlyBr(el) {
    return el.childNodes.length === 1
      && el.childNodes[0].nodeType === 1
      && el.childNodes[0].tagName
      && el.childNodes[0].tagName.toUpperCase() === 'BR';
  }

  // Single DOM traversal shared by text extraction and caret/selection offset mapping.
  function walkDom(root, visitor) {
    let pos = 0;
    let lastChar = '';
    let stopped = false;

    const emitNewline = (parent, offset) => {
      if (visitor.onNewline && visitor.onNewline(parent, offset, pos)) {
        stopped = true;
        return true;
      }
      pos += 1;
      lastChar = '\n';
      return false;
    };

    const walk = (parent, topLevel) => {
      const kids = parent.childNodes;
      if (!kids) return;
      if (visitor.onBoundary && visitor.onBoundary(parent, 0, pos)) {
        stopped = true;
        return;
      }
      let prevWasBlock = false;
      for (let i = 0; i < kids.length; i += 1) {
        const n = kids[i];
        if (n.nodeType === 3) {
          if (prevWasBlock && emitNewline(parent, i)) return;
          const text = normalizePlainText(n.nodeValue);
          if (visitor.onText && visitor.onText(n, text, pos)) {
            stopped = true;
            return;
          }
          if (text) {
            pos += text.length;
            lastChar = text[text.length - 1];
          }
          prevWasBlock = false;
        } else if (n.nodeType === 1) {
          const tag = n.tagName ? n.tagName.toUpperCase() : '';
          if (tag === 'BR') {
            const isLast = i === kids.length - 1;
            const onlyChild = kids.length === 1;
            // Drop a browser's trailing sentinel <br> in an empty box or after a newline.
            if (!(isLast && (pos === 0 || lastChar === '\n' || (!topLevel && onlyChild)))) {
              if (emitNewline(parent, i)) return;
            }
            prevWasBlock = false;
          } else if (SKIP_TAGS.has(tag)) {
            // Skip non-rendered HTML elements so HTML-only paste never copies their text.
          } else if (BLOCK_TAGS.has(tag)) {
            if (((topLevel && i > 0) || (!topLevel && pos > 0 && lastChar !== '\n')) && emitNewline(parent, i)) {
              return;
            }
            if (isOnlyBr(n)) {
              if (visitor.onEmptyBlock && visitor.onEmptyBlock(n, pos)) {
                stopped = true;
                return;
              }
              if (visitor.onBoundary && (visitor.onBoundary(n, 0, pos) || visitor.onBoundary(n, 1, pos))) {
                stopped = true;
                return;
              }
            } else {
              walk(n, false);
              if (stopped) return;
            }
            prevWasBlock = true;
          } else {
            if (prevWasBlock && emitNewline(parent, i)) return;
            walk(n, false);
            if (stopped) return;
            prevWasBlock = false;
          }
        }
        if (visitor.onBoundary && visitor.onBoundary(parent, i + 1, pos)) {
          stopped = true;
          return;
        }
      }
    };

    if (root) walk(root, true);
    return pos;
  }

  function readPlainText(root) {
    if (!root || !root.childNodes || !root.childNodes.length) return '';
    if (root.childNodes.length === 1 && root.childNodes[0].nodeType === 3) {
      return normalizePlainText(root.childNodes[0].nodeValue);
    }
    let out = '';
    walkDom(root, {
      onText: (_n, text) => { out += text; },
      onNewline: () => { out += '\n'; },
    });
    return out;
  }

  function domPointToOffset(root, container, offset) {
    if (!root || !container) return null;
    if (container !== root && (typeof root.contains !== 'function' || !root.contains(container))) return null;
    let found = null;
    walkDom(root, {
      onBoundary: (parent, idx, pos) => {
        if (parent === container && idx === offset) {
          found = pos;
          return true;
        }
        return false;
      },
      onText: (node, _text, pos) => {
        if (node === container) {
          const raw = String(node.nodeValue || '');
          const clamped = Math.max(0, Math.min(raw.length, Number(offset) || 0));
          found = pos + normalizePlainText(raw.slice(0, clamped)).length;
          return true;
        }
        return false;
      },
    });
    return found;
  }

  function offsetToDomPoint(root, target) {
    const t = Math.max(0, Number(target) || 0);
    let found = null;
    let fallback = null;
    walkDom(root, {
      onEmptyBlock: (node, pos) => {
        if (t === pos) {
          found = { node, offset: 0 };
          return true;
        }
        return false;
      },
      onText: (node, text, pos) => {
        if (t >= pos && t <= pos + text.length) {
          const rawLen = String(node.nodeValue || '').length;
          found = { node, offset: Math.min(rawLen, t - pos) };
          return true;
        }
        return false;
      },
      onNewline: (parent, idx, pos) => {
        if (t === pos) {
          found = { node: parent, offset: idx };
          return true;
        }
        if (t === pos + 1) fallback = { node: parent, offset: idx + 1 };
        return false;
      },
    });
    if (found) return found;
    if (fallback) return fallback;
    return { node: root, offset: t === 0 ? 0 : (root.childNodes ? root.childNodes.length : 0) };
  }

  function createChatInputBox(doc, cls, label, opts = {}) {
    const win = doc.defaultView || window;
    const el = doc.createElement('div');
    if (cls) el.className = cls;
    el.setAttribute('contenteditable', 'plaintext-only');
    el.setAttribute('role', 'textbox');
    el.setAttribute('aria-multiline', 'true');
    el.setAttribute('aria-label', label);
    el.dataset.empty = '1';
    el.dataset.rows = '1';

    let isDisabled = false;
    let rows = 1;
    let savedStart = 0;
    let savedEnd = 0;
    const rawFocus = el.focus;

    function syncEmpty() {
      el.dataset.empty = readPlainText(el) === '' ? '1' : '0';
    }

    function readSelection() {
      const len = readPlainText(el).length;
      const sel = win && typeof win.getSelection === 'function' ? win.getSelection() : null;
      if (sel && sel.rangeCount > 0) {
        const anchor = domPointToOffset(el, sel.anchorNode, sel.anchorOffset);
        const focus = domPointToOffset(el, sel.focusNode, sel.focusOffset);
        if (anchor !== null && focus !== null) {
          savedStart = Math.min(anchor, focus);
          savedEnd = Math.max(anchor, focus);
          return { start: savedStart, end: savedEnd };
        }
      }
      return { start: Math.min(savedStart, len), end: Math.min(savedEnd, len) };
    }

    function saveSelection() {
      const sel = readSelection();
      savedStart = sel.start;
      savedEnd = sel.end;
    }

    function onInput() {
      saveSelection();
      syncEmpty();
    }

    function setSelectionRange(start, end) {
      const len = readPlainText(el).length;
      const s = Math.max(0, Math.min(len, Number(start) || 0));
      const e = Math.max(s, Math.min(len, Number(end) || 0));
      savedStart = s;
      savedEnd = e;
      if (doc.activeElement !== el || !win || typeof win.getSelection !== 'function' || typeof doc.createRange !== 'function') {
        return;
      }
      const sel = win.getSelection();
      if (!sel) return;
      const pStart = offsetToDomPoint(el, s);
      const pEnd = offsetToDomPoint(el, e);
      const range = doc.createRange();
      range.setStart(pStart.node, pStart.offset);
      range.setEnd(pEnd.node, pEnd.offset);
      sel.removeAllRanges();
      sel.addRange(range);
    }

    function setValue(next) {
      const str = normalizePlainText(next);
      if (str === '' && el.childNodes.length === 0) {
        savedStart = 0;
        savedEnd = 0;
        syncEmpty();
        return;
      }
      if (str !== '' && el.childNodes.length === 1 && el.childNodes[0].nodeType === 3
          && el.childNodes[0].nodeValue === str) {
        syncEmpty();
        return;
      }
      const hadFocus = doc.activeElement === el;
      const cur = hadFocus ? readSelection() : null;
      el.textContent = str;
      if (hadFocus && cur) {
        setSelectionRange(Math.min(cur.start, str.length), Math.min(cur.end, str.length));
      } else {
        savedStart = str.length;
        savedEnd = str.length;
      }
      syncEmpty();
    }

    function setDisabled(next) {
      const flag = Boolean(next);
      isDisabled = flag;
      if (flag) {
        el.setAttribute('contenteditable', 'false');
        el.setAttribute('aria-disabled', 'true');
        el.removeAttribute('tabindex');
        if (doc.activeElement === el && typeof el.blur === 'function') el.blur();
      } else {
        el.setAttribute('contenteditable', 'plaintext-only');
        el.removeAttribute('aria-disabled');
        el.removeAttribute('tabindex');
      }
    }

    Object.defineProperties(el, {
      value: {
        configurable: true,
        get: () => readPlainText(el),
        set: setValue,
      },
      disabled: {
        configurable: true,
        get: () => isDisabled,
        set: setDisabled,
      },
      placeholder: {
        configurable: true,
        get: () => el.getAttribute('data-placeholder') || '',
        set: (v) => {
          const text = v === undefined || v === null ? '' : String(v);
          if (text) {
            el.setAttribute('data-placeholder', text);
            el.setAttribute('aria-placeholder', text);
          } else {
            el.removeAttribute('data-placeholder');
            el.removeAttribute('aria-placeholder');
          }
        },
      },
      rows: {
        configurable: true,
        get: () => rows,
        set: (v) => {
          rows = Math.max(1, Math.floor(Number(v) || 1));
          el.dataset.rows = String(rows);
        },
      },
      selectionStart: {
        configurable: true,
        get: () => readSelection().start,
      },
      selectionEnd: {
        configurable: true,
        get: () => readSelection().end,
      },
      focus: {
        configurable: true,
        value: (focusOpts) => {
          if (isDisabled) return;
          const hadFocus = doc.activeElement === el;
          rawFocus.call(el, focusOpts);
          if (!hadFocus && doc.activeElement === el) {
            setSelectionRange(savedStart, savedEnd);
          }
        },
      },
      setSelectionRange: {
        configurable: true,
        value: setSelectionRange,
      },
      setRangeText: {
        configurable: true,
        value: (replacement, start, end, selectMode = 'preserve') => {
          const val = readPlainText(el);
          const cur = readSelection();
          const s = start === undefined ? cur.start : Math.max(0, Math.min(val.length, Number(start) || 0));
          const e = end === undefined ? cur.end : Math.max(s, Math.min(val.length, Number(end) || 0));
          const rep = normalizePlainText(replacement);
          const next = val.slice(0, s) + rep + val.slice(e);
          setValue(next);
          if (selectMode === 'select') {
            setSelectionRange(s, s + rep.length);
          } else if (selectMode === 'start') {
            setSelectionRange(s, s);
          } else if (selectMode === 'end') {
            setSelectionRange(s + rep.length, s + rep.length);
          } else {
            const delta = rep.length - (e - s);
            const ns = cur.start > e ? cur.start + delta : (cur.start > s ? s : cur.start);
            const ne = cur.end > e ? cur.end + delta : (cur.end > s ? s + rep.length : cur.end);
            setSelectionRange(ns, ne);
          }
        },
      },
    });

    el.addEventListener('input', onInput);
    el.addEventListener('keyup', saveSelection);
    el.addEventListener('mouseup', saveSelection);
    el.addEventListener('blur', saveSelection);
    el.addEventListener('paste', (ev) => {
      if (isDisabled) {
        ev.preventDefault();
        return;
      }
      const cd = ev.clipboardData;
      if (!cd) return;
      if (typeof opts.onPasteFiles === 'function' && opts.onPasteFiles(ev, cd)) return;
      const getData = typeof cd.getData === 'function' ? (t) => String(cd.getData(t) || '') : () => '';
      const html = getData('text/html');
      if (!html) return;
      ev.preventDefault();
      let plain = getData('text/plain');
      if (!plain && win && typeof win.DOMParser === 'function') {
        const parsed = new win.DOMParser().parseFromString(html, 'text/html');
        plain = readPlainText(parsed.body);
      }
      plain = normalizePlainText(plain);
      if (!plain) return;
      let inserted = false;
      if (typeof doc.execCommand === 'function') {
        try {
          inserted = Boolean(doc.execCommand('insertText', false, plain));
        } catch {
          inserted = false;
        }
      }
      if (!inserted) {
        el.setRangeText(plain, undefined, undefined, 'end');
        syncEmpty();
        el.dispatchEvent(new win.Event('input', { bubbles: true }));
      }
    });

    return el;
  }

  window.DASH_TERM_CHAT_INPUT = Object.freeze({
    normalizePlainText,
    readPlainText,
    createChatInputBox,
  });
})();

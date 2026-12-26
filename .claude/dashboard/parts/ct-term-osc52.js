// SPDX-License-Identifier: Apache-2.0
// Write-only OSC 52 clipboard handler for the xterm.js terminal adapter (parts/ct-term.js, #3754).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const MAX_OSC52_BYTES = 64 * 1024;
  const MAX_OSC52_B64_LEN = Math.ceil(MAX_OSC52_BYTES / 3) * 4;
  const BASE64_RE = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

  function decodeOsc52Base64(b64, win) {
    if (b64 === '') return '';
    if (b64.length > MAX_OSC52_B64_LEN || !BASE64_RE.test(b64)) return null;
    try {
      const bin = win.atob(b64);
      if (bin.length > MAX_OSC52_BYTES) return null;
      const bytes = Uint8Array.from(bin, (ch) => ch.charCodeAt(0));
      return new win.TextDecoder('utf-8', { fatal: true }).decode(bytes);
    } catch {
      return null;
    }
  }

  function handleOsc52Payload(win, data) {
    const sep = data.indexOf(';');
    if (sep < 0) return;
    const sel = data.slice(0, sep);
    if (sel && (!sel.includes('c') || !/^[cps0-7]+$/.test(sel))) return;
    const b64 = data.slice(sep + 1).replace(/[\r\n]/g, '');
    if (b64 === '?') return;
    const text = decodeOsc52Base64(b64, win);
    if (text === null) return;
    try {
      win.navigator.clipboard?.writeText?.(text)?.catch(() => {});
    } catch {
      // Clipboard permission failures must not interrupt terminal output.
    }
  }

  function installOsc52(term, win) {
    if (typeof term.parser?.registerOscHandler !== 'function') return null;
    return term.parser.registerOscHandler(52, (data) => {
      handleOsc52Payload(win, data);
      return true;
    });
  }

  window.CT_TERM_OSC52 = Object.freeze({ MAX_OSC52_BYTES, installOsc52 });
})();

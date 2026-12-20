// SPDX-License-Identifier: Apache-2.0
// Write-only OSC 52 clipboard scanner for the xterm.js terminal adapter (parts/ct-term.js, #3754).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const MAX_OSC52_BYTES = 64 * 1024;
  const MAX_OSC52_B64_LEN = Math.ceil(MAX_OSC52_BYTES / 3) * 4;
  const MAX_OSC52_CODE_LEN = 4;
  const MAX_OSC52_PC_LEN = 16;
  const BASE64_RE = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

  function createOsc52State() {
    return { mode: 'idle', code: '', pc: '', pd: '' };
  }

  function resetOsc52(osc) {
    osc.mode = 'idle';
    osc.code = '';
    osc.pc = '';
    osc.pd = '';
  }

  function skipOsc52(osc) {
    osc.mode = 'skip';
    osc.code = '';
    osc.pc = '';
    osc.pd = '';
  }

  function isOsc52SelByte(b) {
    return b === 0x63 || b === 0x70 || b === 0x73 || (b >= 0x30 && b <= 0x37);
  }

  function isBase64Byte(b) {
    return (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
      || (b >= 0x30 && b <= 0x39) || b === 0x2b || b === 0x2f || b === 0x3d;
  }

  function decodeOsc52Base64(b64, win) {
    if (b64 === '') return '';
    if (!b64 || b64.length > MAX_OSC52_B64_LEN || !BASE64_RE.test(b64)) return null;
    if (!win || typeof win.atob !== 'function' || typeof win.TextDecoder !== 'function') return null;
    let bin;
    try {
      bin = win.atob(b64);
    } catch {
      return null;
    }
    if (bin.length > MAX_OSC52_BYTES) return null;
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) bytes[i] = bin.charCodeAt(i);
    try {
      return new win.TextDecoder('utf-8', { fatal: true }).decode(bytes);
    } catch {
      return null;
    }
  }

  function writeOsc52Clipboard(win, b64) {
    const clip = win && win.navigator && win.navigator.clipboard;
    if (!clip || typeof clip.writeText !== 'function') return;
    const text = decodeOsc52Base64(b64, win);
    if (text === null) return;
    try {
      const res = clip.writeText(text);
      if (res && typeof res.catch === 'function') res.catch(() => {});
    } catch {
      // Missing clipboard permission or unfocused document; leave terminal stream intact.
    }
  }

  function isOsc52Abort(b) {
    return b === 0x18 || b === 0x1a;
  }

  function stepOsc52Esc(osc, b) {
    if (b === 0x5d) {
      osc.mode = 'code';
      osc.code = '';
    } else if (b !== 0x1b) {
      resetOsc52(osc);
    }
  }

  function stepOsc52Skip(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) osc.mode = 'esc';
  }

  function stepOsc52Code(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) { resetOsc52(osc); osc.mode = 'esc'; }
    else if (b === 0x3b) {
      if (osc.code === '52') { osc.mode = 'pc'; osc.pc = ''; }
      else skipOsc52(osc);
    } else if (b >= 0x30 && b <= 0x39 && osc.code.length < MAX_OSC52_CODE_LEN) {
      osc.code += String.fromCharCode(b);
    } else {
      skipOsc52(osc);
    }
  }

  function stepOsc52Pc(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) { resetOsc52(osc); osc.mode = 'esc'; }
    else if (b === 0x3b) {
      if (osc.pc === '' || osc.pc.includes('c')) { osc.mode = 'pd'; osc.pd = ''; }
      else skipOsc52(osc);
    } else if (isOsc52SelByte(b) && osc.pc.length < MAX_OSC52_PC_LEN) {
      osc.pc += String.fromCharCode(b);
    } else {
      skipOsc52(osc);
    }
  }

  function stepOsc52Pd(osc, b, win) {
    if (isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x07) {
      const payload = osc.pd;
      resetOsc52(osc);
      writeOsc52Clipboard(win, payload);
    } else if (b === 0x1b) {
      osc.mode = 'pd_esc';
    } else if (b === 0x0d || b === 0x0a) {
      // Allow line-wrapped base64 payloads emitted by multiplexers and CLI tools.
    } else if (isBase64Byte(b) && osc.pd.length < MAX_OSC52_B64_LEN) {
      osc.pd += String.fromCharCode(b);
    } else {
      // Rejects '?' read queries, invalid bytes, and oversized payloads in O(1) space.
      skipOsc52(osc);
    }
  }

  function stepOsc52PdEsc(osc, b, win) {
    const payload = osc.pd;
    resetOsc52(osc);
    if (b === 0x5c) writeOsc52Clipboard(win, payload);
    else if (b === 0x5d) osc.mode = 'code';
    else if (b === 0x1b) osc.mode = 'esc';
  }

  const OSC52_STEPS = {
    esc: stepOsc52Esc,
    skip: stepOsc52Skip,
    code: stepOsc52Code,
    pc: stepOsc52Pc,
    pd: stepOsc52Pd,
    pd_esc: stepOsc52PdEsc,
  };

  // Scans raw PTY bytes for 7-bit OSC 52 write-only copy sequences (ESC ] 52 ; <Pc> ; <Pd> BEL|ESC \).
  // Ignores 8-bit C1 controls so UTF-8 continuation bytes (0x9c/0x9d) never trigger or end parsing.
  function scanOsc52Chunk(state, chunk) {
    const osc = state.osc52;
    for (let i = 0; i < chunk.byteLength; i += 1) {
      if (osc.mode === 'idle') {
        const nextEsc = chunk.indexOf(0x1b, i);
        if (nextEsc === -1) break;
        osc.mode = 'esc';
        i = nextEsc;
        continue;
      }
      OSC52_STEPS[osc.mode](osc, chunk[i], state.win);
    }
  }

  window.CT_TERM_OSC52 = Object.freeze({
    MAX_OSC52_BYTES,
    createOsc52State,
    resetOsc52,
    scanOsc52Chunk,
  });
})();

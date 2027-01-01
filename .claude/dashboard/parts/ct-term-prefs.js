// SPDX-License-Identifier: Apache-2.0
// Display preferences, curated ANSI palettes, desktop editing chords, context copy, and keyboard mode
// tracking/recovery helpers for the xterm.js terminal adapter (parts/ct-term.js, #4502).
(() => {
  'use strict';

  const PREFS_STORE_KEY = 'conveyor-terminal-prefs-1';
  const FONT_SIZE_MIN = 8;
  const FONT_SIZE_MAX = 22;
  const SPLIT_RATIO_MIN = 20;
  const SPLIT_RATIO_MAX = 80;
  const SPLIT_RATIO_DEFAULT = 50;
  const DEFAULT_CONTEXT_ROWS = 800;
  const MAX_KITTY_STACK = 16;
  const ESC = '\u001b';
  const VALID_PALETTES = new Set(['follow', 'light', 'dark']);
  const VALID_CONTRAST = new Set(['standard', 'enhanced']);
  const VALID_CURSORS = new Set(['block', 'bar', 'underline']);
  const VALID_SPLIT_ORIENTATIONS = new Set(['horizontal', 'vertical']);
  const VALID_MOBILE_SIZING = new Set(['auto', 'fit', 'wide']);
  const VALID_VIEW_MODES = new Set(['terminal', 'chat']);

  const PALETTES = Object.freeze({
    dark: Object.freeze({
      background: '#0b0e14',
      foreground: '#e6ebf4',
      black: '#1e2534',
      red: '#ff7b72',
      green: '#74dfa3',
      yellow: '#f3c46c',
      blue: '#79b8ff',
      magenta: '#d2a8ff',
      cyan: '#72d5e8',
      white: '#d0d7e4',
      brightBlack: '#7c879d',
      brightRed: '#ffa198',
      brightGreen: '#9bf0be',
      brightYellow: '#fae09e',
      brightBlue: '#93abff',
      brightMagenta: '#e2c5ff',
      brightCyan: '#99e6f4',
      brightWhite: '#f4f7fb',
    }),
    light: Object.freeze({
      background: '#e6e9ef',
      foreground: '#2b3040',
      black: '#171c26',
      red: '#b42318',
      green: '#067647',
      yellow: '#8a5a00',
      blue: '#1d4ed8',
      magenta: '#7e22ce',
      cyan: '#0e7490',
      white: '#e5e9f2',
      brightBlack: '#525f75',
      brightRed: '#d92d20',
      brightGreen: '#079455',
      brightYellow: '#9f6800',
      brightBlue: '#2563eb',
      brightMagenta: '#9333ea',
      brightCyan: '#0891b2',
      brightWhite: '#ffffff',
    }),
  });

  // Local mode-reset sequences written to xterm.js without sending to tmux/PTY.
  const LOCAL_RESET_SEQ = [
    `${ESC}[?1000l`, `${ESC}[?1002l`, `${ESC}[?1003l`, `${ESC}[?1004l`,
    `${ESC}[?1005l`, `${ESC}[?1006l`, `${ESC}[?1015l`, `${ESC}[?1016l`,
    `${ESC}[?1049l`, `${ESC}[?1047l`, `${ESC}[?47l`,
    `${ESC}[?2004l`, `${ESC}[?2026l`, `${ESC}[?25h`, `${ESC}[0m`,
    `${ESC}[=0;1u`, `${ESC}[>4;0m`,
  ].join('');

  const DEFAULT_PREFS = Object.freeze({
    palette: 'follow',
    fontSize: null,
    contrast: 'standard',
    cursorStyle: 'block',
    cursorBlink: true,
    ligatures: false,
    copyOnSelect: false,
    macOptionIsMeta: false,
    splitRatio: SPLIT_RATIO_DEFAULT,
    desktopTabs: 'rows',
    tabletTabs: 'phone',
    splitOrientation: 'horizontal',
    mobileSizing: 'auto',
    viewMode: 'terminal',
  });

  function isMacPlatform(win) {
    const nav = win && win.navigator;
    const plat = (nav && ((nav.userAgentData && nav.userAgentData.platform) || nav.platform || nav.userAgent)) || '';
    return /mac|iphone|ipad|ipod/i.test(String(plat));
  }

  function isLightColor(hex) {
    const raw = typeof hex === 'string' ? hex.trim() : '';
    const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(raw);
    if (!m) return false;
    return 0.299 * parseInt(m[1], 16) + 0.587 * parseInt(m[2], 16) + 0.114 * parseInt(m[3], 16) > 128;
  }

  function clampFontSize(value) {
    if (typeof value !== 'number' || !Number.isFinite(value)) return null;
    return Math.min(FONT_SIZE_MAX, Math.max(FONT_SIZE_MIN, Math.round(value)));
  }

  function clampSplitRatio(value) {
    if (typeof value !== 'number' || !Number.isFinite(value)) return SPLIT_RATIO_DEFAULT;
    return Math.min(SPLIT_RATIO_MAX, Math.max(SPLIT_RATIO_MIN, Math.round(value)));
  }

  const TAB_LAYOUTS = new Set(['rows', 'groups', 'menu']);

  function normalizePrefs(raw) {
    const obj = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {};
    return {
      palette: VALID_PALETTES.has(obj.palette) ? obj.palette : DEFAULT_PREFS.palette,
      fontSize: clampFontSize(obj.fontSize),
      contrast: VALID_CONTRAST.has(obj.contrast) ? obj.contrast : DEFAULT_PREFS.contrast,
      cursorStyle: VALID_CURSORS.has(obj.cursorStyle) ? obj.cursorStyle : DEFAULT_PREFS.cursorStyle,
      cursorBlink: typeof obj.cursorBlink === 'boolean' ? obj.cursorBlink : DEFAULT_PREFS.cursorBlink,
      ligatures: obj.ligatures === true,
      copyOnSelect: obj.copyOnSelect === true,
      macOptionIsMeta: obj.macOptionIsMeta === true,
      splitRatio: clampSplitRatio(obj.splitRatio),
      desktopTabs: TAB_LAYOUTS.has(obj.desktopTabs) ? obj.desktopTabs : DEFAULT_PREFS.desktopTabs,
      tabletTabs: TAB_LAYOUTS.has(obj.tabletTabs) ? obj.tabletTabs : DEFAULT_PREFS.tabletTabs,
      splitOrientation: VALID_SPLIT_ORIENTATIONS.has(obj.splitOrientation) ? obj.splitOrientation : DEFAULT_PREFS.splitOrientation,
      mobileSizing: VALID_MOBILE_SIZING.has(obj.mobileSizing) ? obj.mobileSizing : DEFAULT_PREFS.mobileSizing,
      viewMode: VALID_VIEW_MODES.has(obj.viewMode) ? obj.viewMode : DEFAULT_PREFS.viewMode,
    };
  }

  function readPrefsWithMeta(win) {
    try {
      const raw = win && win.localStorage && win.localStorage.getItem(PREFS_STORE_KEY);
      if (!raw) return { prefs: Object.assign({}, DEFAULT_PREFS), hasCursorBlink: false };
      const parsed = JSON.parse(raw);
      const hasCursorBlink = Boolean(parsed && typeof parsed === 'object' && !Array.isArray(parsed) && typeof parsed.cursorBlink === 'boolean');
      return { prefs: normalizePrefs(parsed), hasCursorBlink };
    } catch {
      return { prefs: Object.assign({}, DEFAULT_PREFS), hasCursorBlink: false };
    }
  }

  function readPrefs(win) {
    return readPrefsWithMeta(win).prefs;
  }

  function writePrefs(win, patch) {
    const next = normalizePrefs(Object.assign({}, readPrefs(win), patch || {}));
    try {
      if (win && win.localStorage && typeof win.localStorage.setItem === 'function') {
        win.localStorage.setItem(PREFS_STORE_KEY, JSON.stringify(next));
      }
    } catch { /* Private storage can be unavailable. */ }
    return next;
  }

  function buildTheme(bg, fg, forcedPalette) {
    if (forcedPalette === 'light' || forcedPalette === 'dark') {
      const p = PALETTES[forcedPalette];
      return Object.assign({}, p, {
        cursor: p.foreground,
        cursorAccent: p.background,
        selectionBackground: p.foreground,
        selectionForeground: p.background,
      });
    }
    const background = typeof bg === 'string' ? bg.trim() : '';
    const foreground = typeof fg === 'string' ? fg.trim() : '';
    if (!background || !foreground) return null;
    const p = isLightColor(background) ? PALETTES.light : PALETTES.dark;
    return Object.assign({}, p, {
      background,
      foreground,
      cursor: foreground,
      cursorAccent: background,
      selectionBackground: foreground,
      selectionForeground: background,
    });
  }

  function contrastRatioFor(contrast, bg) {
    if (isLightColor(bg)) return contrast === 'enhanced' ? 7 : 4.5;
    return contrast === 'enhanced' ? 4.5 : 1;
  }

  function applyPrefsToOptions(base, prefs, hasStoredBlink) {
    const p = normalizePrefs(prefs);
    base.cursorStyle = p.cursorStyle;
    if (hasStoredBlink || typeof base.cursorBlink !== 'boolean') {
      base.cursorBlink = p.cursorBlink;
    }
    base.macOptionIsMeta = p.macOptionIsMeta;
    if (p.fontSize !== null) base.fontSize = p.fontSize;
    if (p.palette === 'light' || p.palette === 'dark') base.theme = buildTheme('', '', p.palette);
    base.minimumContrastRatio = contrastRatioFor(p.contrast, base.theme && base.theme.background);
    return base;
  }

  let firaCode;

  async function loadFiraCode(win, doc) {
    if (!win.FontFace || !doc.fonts) throw new Error('This browser cannot load web fonts.');
    const faces = await Promise.all(['Regular', 'Bold'].map((style) => {
      const url = `/vendor/firacode/FiraCode-${style}.woff2`;
      return new win.FontFace('Fira Code', `url(${url})`, {
        weight: style === 'Bold' ? '700' : '400',
      }).load();
    }));
    for (const face of faces) doc.fonts.add(face);
  }

  function applyLigatureFont(state, enabled) {
    if (enabled === Boolean(state.fontRequest)) return;
    const opts = state.term.options;
    if (!enabled) {
      const { family } = state.fontRequest;
      state.fontRequest = null;
      if (opts.fontFamily !== family) {
        opts.fontFamily = family;
        state.deps.onFontChange?.();
      }
      return;
    }
    const request = { family: opts.fontFamily };
    state.fontRequest = request;
    const current = () => !state.disposed && state.fontRequest === request && state.deps.isCurrent?.() !== false;
    // All panes share the download. A later opt-in can retry a failed load.
    firaCode ??= loadFiraCode(state.win, state.doc).catch((err) => {
      firaCode = null;
      throw err;
    });
    firaCode.then(() => {
      if (!current()) return;
      opts.fontFamily = request.family ? `"Fira Code", ${request.family}` : '"Fira Code"';
      state.deps.onFontChange?.();
    }, (err) => {
      if (current()) state.onNotice?.(`Could not load Fira Code. ${err.message || err}`);
    });
  }

  function applyPrefsLive(state, rawPrefs, helpers) {
    if (state.disposed || !state.term) return false;
    const prefs = normalizePrefs(rawPrefs);
    state.contrast = prefs.contrast;
    const opts = state.term.options;
    if (opts) {
      opts.cursorStyle = prefs.cursorStyle;
      opts.cursorBlink = prefs.cursorBlink;
      opts.macOptionIsMeta = prefs.macOptionIsMeta;
      if (prefs.fontSize !== null && opts.fontSize !== prefs.fontSize) {
        opts.fontSize = prefs.fontSize;
      }
      if (prefs.palette === 'light' || prefs.palette === 'dark') {
        opts.theme = buildTheme('', '', prefs.palette);
      }
      opts.minimumContrastRatio = contrastRatioFor(prefs.contrast, opts.theme && opts.theme.background);
    }
    state.copyOnSelect = prefs.copyOnSelect;
    if (prefs.ligatures && !state.ligaturesAddon && state.LigaturesAddon && helpers.tryLoadLigatures) {
      state.ligaturesAddon = helpers.tryLoadLigatures(state.term, state.LigaturesAddon);
    } else if (!prefs.ligatures && state.ligaturesAddon && helpers.disposeOne) {
      helpers.disposeOne(state.ligaturesAddon);
      state.ligaturesAddon = null;
    }
    applyLigatureFont(state, prefs.ligatures);
    return true;
  }

  function editingKeySequence(ev, kittyFlags, isMac) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return null;
    const key = typeof ev.key === 'string' ? ev.key : '';
    const lower = key.toLowerCase();
    if (ev.ctrlKey && ev.shiftKey && !ev.altKey && !ev.metaKey && lower === 'c') {
      return { type: 'copy' };
    }
    if (key === 'Enter' && ev.ctrlKey && !ev.altKey && !ev.metaKey && !ev.shiftKey) {
      return { type: 'input', data: `${ESC}[13;5u` };
    }
    if (isMac && ev.metaKey && !ev.ctrlKey && !ev.altKey && !ev.shiftKey) {
      if (key === 'Backspace') return { type: 'input', data: '\x15' };
      if (key === 'Delete') return { type: 'input', data: '\x0b' };
      if (key === 'ArrowLeft') return { type: 'input', data: kittyFlags > 0 ? `${ESC}[H` : '\x01' };
      if (key === 'ArrowRight') return { type: 'input', data: kittyFlags > 0 ? `${ESC}[F` : '\x05' };
      if (key === 'ArrowUp') return { type: 'scroll', to: 'top' };
      if (key === 'ArrowDown') return { type: 'scroll', to: 'bottom' };
    }
    return null;
  }

  function getRecentContext(term, maxRows) {
    const buffer = term && term.buffer && term.buffer.active;
    if (!buffer || typeof buffer.getLine !== 'function') return '';
    const limit = typeof maxRows === 'number' && maxRows > 0 ? Math.floor(maxRows) : DEFAULT_CONTEXT_ROWS;
    const total = typeof buffer.length === 'number' ? buffer.length : 0;
    if (total <= 0) return '';
    const start = Math.max(0, total - limit);
    const out = [];
    for (let y = start; y < total; y += 1) {
      const line = buffer.getLine(y);
      if (!line || typeof line.translateToString !== 'function') continue;
      const next = y + 1 < total ? buffer.getLine(y + 1) : null;
      const text = line.translateToString(!(next && next.isWrapped));
      if (y > start && line.isWrapped && out.length > 0) {
        out[out.length - 1] += text;
      } else {
        out.push(text);
      }
    }
    while (out.length > 0 && out[out.length - 1] === '') out.pop();
    return out.join('\n');
  }

  function activeKittyStack(state) {
    return state.altScreen ? state.altKittyStack : state.mainKittyStack;
  }

  function resetActiveKeyboardModes(state) {
    activeKittyStack(state).length = 0;
    state.modifyOtherKeys = 0;
  }

  function hasAltScreenParam(params) {
    for (let i = 0; i < params.length; i += 1) {
      if (params[i] === 47 || params[i] === 1047 || params[i] === 1049) return true;
    }
    return false;
  }

  function applySgrMouseParams(state, params, enable) {
    for (let i = 0; i < params.length; i += 1) {
      if (params[i] === 1006) state.sgrMouse = enable;
      else if (enable && params[i] === 1016) state.sgrMouse = false;
    }
  }

  function shiftEnterSequence(state) {
    const stack = activeKittyStack(state);
    const kittyFlags = stack.length > 0 ? stack[stack.length - 1] : 0;
    if (kittyFlags > 0) return `${ESC}[13;2u`;
    if (state.modifyOtherKeys >= 1) return `${ESC}[27;2;13~`;
    return `${ESC}\r`;
  }

  function trackKeyboardModes(state, term) {
    const parser = term && term.parser;
    if (!parser || typeof parser.registerCsiHandler !== 'function') return;
    const add = (sub) => { if (sub && typeof sub.dispose === 'function') state.disposables.push(sub); };
    add(parser.registerCsiHandler({ prefix: '>', final: 'u' }, (params) => {
      const stack = activeKittyStack(state);
      const flags = typeof params[0] === 'number' && params[0] >= 0 ? Math.floor(params[0]) : 0;
      if (stack.length >= MAX_KITTY_STACK) stack.shift();
      stack.push(flags);
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '<', final: 'u' }, (params) => {
      const stack = activeKittyStack(state);
      const count = typeof params[0] === 'number' && params[0] > 0 ? Math.floor(params[0]) : 1;
      for (let i = 0; i < count && stack.length > 0; i += 1) stack.pop();
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '=', final: 'u' }, (params) => {
      const stack = activeKittyStack(state);
      const flags = typeof params[0] === 'number' && params[0] >= 0 ? Math.floor(params[0]) : 0;
      const mode = typeof params[1] === 'number' ? Math.floor(params[1]) : 1;
      const cur = stack.length > 0 ? stack[stack.length - 1] : 0;
      const next = mode === 2 ? (cur | flags) : (mode === 3 ? (cur & ~flags) : flags);
      if (stack.length === 0) stack.push(next);
      else stack[stack.length - 1] = next;
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '>', final: 'm' }, (params) => {
      if (params[0] !== 4) return false;
      const level = typeof params[1] === 'number' && params[1] >= 0 ? Math.min(2, Math.floor(params[1])) : 0;
      state.modifyOtherKeys = level;
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '?', final: 'h' }, (params) => {
      if (hasAltScreenParam(params)) state.altScreen = true;
      applySgrMouseParams(state, params, true);
      return false;
    }));
    add(parser.registerCsiHandler({ prefix: '?', final: 'l' }, (params) => {
      if (hasAltScreenParam(params)) state.altScreen = false;
      applySgrMouseParams(state, params, false);
      return false;
    }));
    add(parser.registerCsiHandler({ intermediates: '!', final: 'p' }, () => {
      resetActiveKeyboardModes(state);
      state.sgrMouse = false;
      return false;
    }));
    if (typeof parser.registerEscHandler === 'function') {
      add(parser.registerEscHandler({ final: 'c' }, () => {
        resetActiveKeyboardModes(state);
        state.altScreen = false;
        state.sgrMouse = false;
        return false;
      }));
    }
  }

  function resetTerminalModes(state) {
    if (state.disposed || !state.term) return false;
    state.mainKittyStack.length = 0;
    state.altKittyStack.length = 0;
    state.altScreen = false;
    state.sgrMouse = false;
    state.modifyOtherKeys = 0;
    state.inPaste = false;
    state.pendingUserInput = false;
    if (typeof state.term.write === 'function') state.term.write(LOCAL_RESET_SEQ);
    return true;
  }

  window.CT_TERM_PREFS = Object.freeze({
    PREFS_STORE_KEY,
    FONT_SIZE_MIN,
    FONT_SIZE_MAX,
    SPLIT_RATIO_MIN,
    SPLIT_RATIO_MAX,
    SPLIT_RATIO_DEFAULT,
    DEFAULT_CONTEXT_ROWS,
    MAX_KITTY_STACK,
    PALETTES,
    DEFAULT_PREFS,
    LOCAL_RESET_SEQ,
    isMacPlatform,
    isLightColor,
    clampFontSize,
    clampSplitRatio,
    normalizePrefs,
    readPrefsWithMeta,
    readPrefs,
    writePrefs,
    buildTheme,
    contrastRatioFor,
    applyPrefsToOptions,
    applyLigatureFont,
    applyPrefsLive,
    activeKittyStack,
    shiftEnterSequence,
    trackKeyboardModes,
    editingKeySequence,
    getRecentContext,
    resetTerminalModes,
  });
})();

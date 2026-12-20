// SPDX-License-Identifier: Apache-2.0
// Search helpers for the xterm.js terminal adapter (parts/ct-term.js, #3842).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const MAX_SEARCH_LEN = 500;
  const SEARCH_DECORATIONS_DARK = Object.freeze({
    matchBackground: '#3b4b75', matchBorder: '#5f7ec2', matchOverviewRuler: '#93abff',
    activeMatchBackground: '#9a6b16', activeMatchBorder: '#f3c46c', activeMatchColorOverviewRuler: '#f3c46c',
  });
  const SEARCH_DECORATIONS_LIGHT = Object.freeze({
    matchBackground: '#d5e0fc', matchBorder: '#7d9be8', matchOverviewRuler: '#2a4fcf',
    activeMatchBackground: '#f7d58b', activeMatchBorder: '#b06d00', activeMatchColorOverviewRuler: '#804400',
  });

  function isLightTheme(state) {
    const theme = state.term && state.term.options && state.term.options.theme;
    const bg = theme && typeof theme.background === 'string' ? theme.background.trim() : '';
    const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(bg);
    if (!m) return false;
    return 0.299 * parseInt(m[1], 16) + 0.587 * parseInt(m[2], 16) + 0.114 * parseInt(m[3], 16) > 128;
  }

  function clearSearchAdapter(state) {
    if (state.disposed || !state.term) return false;
    if (state.searchAddon && typeof state.searchAddon.clearDecorations === 'function') {
      state.searchAddon.clearDecorations();
    }
    if (typeof state.term.clearSelection === 'function') state.term.clearSelection();
    return true;
  }

  function runSearch(state, method, query, opts) {
    if (state.disposed || !state.term || !state.searchAddon) return false;
    const term = typeof query === 'string' ? query.slice(0, MAX_SEARCH_LEN) : '';
    if (!term) { clearSearchAdapter(state); return false; }
    const searchOpts = {
      caseSensitive: Boolean(opts && opts.caseSensitive),
      regex: Boolean(opts && opts.regex),
      decorations: isLightTheme(state) ? SEARCH_DECORATIONS_LIGHT : SEARCH_DECORATIONS_DARK,
    };
    if (method === 'findNext' && opts && opts.incremental) searchOpts.incremental = true;
    const fn = state.searchAddon[method];
    if (typeof fn !== 'function') return false;
    try {
      return Boolean(fn.call(state.searchAddon, term, searchOpts));
    } catch (err) {
      if (err && err.name === 'SyntaxError') {
        clearSearchAdapter(state);
        return false;
      }
      throw err;
    }
  }

  window.CT_TERM_SEARCH = Object.freeze({
    MAX_SEARCH_LEN,
    clearSearchAdapter,
    runSearch,
  });
})();

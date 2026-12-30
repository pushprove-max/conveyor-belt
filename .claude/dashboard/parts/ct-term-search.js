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
    const bg = theme && typeof theme.background === 'string' ? theme.background : '';
    return window.CT_TERM_PREFS.isLightColor(bg);
  }

  function attachSearchResults(state) {
    disposeSearchResults(state);
    if (state.disposed || !state.searchAddon || typeof state.searchAddon.onDidChangeResults !== 'function') return;
    state.searchResultsSub = state.searchAddon.onDidChangeResults((ev) => {
      if (state.disposed || !state.searchResultListeners) return;
      const resultIndex = ev && Number.isInteger(ev.resultIndex) ? ev.resultIndex : -1;
      const resultCount = ev && Number.isInteger(ev.resultCount) && ev.resultCount >= 0 ? ev.resultCount : 0;
      for (const cb of state.searchResultListeners) cb({ resultIndex, resultCount });
    });
  }

  function disposeSearchResults(state) {
    const sub = state.searchResultsSub;
    state.searchResultsSub = null;
    if (sub && typeof sub.dispose === 'function') sub.dispose();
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
    try {
      return Boolean(state.searchAddon[method](term, searchOpts));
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
    attachSearchResults,
    disposeSearchResults,
    clearSearchAdapter,
    runSearch,
  });
})();
